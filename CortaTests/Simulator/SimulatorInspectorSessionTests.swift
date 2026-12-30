// Copyright 2026 Noah Qin
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Testing

@testable import Corta

@MainActor
struct SimulatorInspectorSessionTests {
    private let first = SimulatorActionTarget(
        udid: "A", platform: "ios", epoch: 1, session: UUID(), androidSerial: nil)
    private let second = SimulatorActionTarget(
        udid: "B", platform: "ios", epoch: 2, session: UUID(), androidSerial: nil)
    private let android = SimulatorActionTarget(
        udid: "android:Twin", platform: "android", epoch: 3, session: UUID(), androidSerial: "emulator-5554")
    private let initial = SimulatorInspectorState(
        appearance: .light, contentSize: .large, increaseContrast: false, reduceMotion: true)

    @discardableResult
    private func load(
        _ session: SimulatorInspectorSession, _ target: SimulatorActionTarget,
        read: @escaping @MainActor () async -> SimulatorInspectorState
    ) -> Task<Void, Never>? {
        session.load(target, isCurrent: { true }, read: { publish in
            let result = await read()
            for field in SimulatorInspectorField.allCases { publish(field, result) }
        })
    }

    @Test func partialReadDoesNotInventValuesOrBlockOtherSettings() async {
        let session = SimulatorInspectorSession()
        #expect(session.confirmed.appearance == nil)
        #expect(session.confirmed.contentSize == nil)
        #expect(session.confirmed.reduceMotion == nil)
        #expect(session.confirmed.increaseContrast == nil)
        var partial = initial
        partial.reduceMotion = nil
        await load(session, first) { partial }?.value
        #expect(session.needsRead)
        await session.apply(.contrast(true), to: first, write: {}, didCommit: {})?.value
        #expect(session.confirmed.increaseContrast == true)
        #expect(session.confirmed.reduceMotion == nil)
        await load(session, first) { initial }?.value
        #expect(!session.needsRead)
    }

    @Test func writesWaitForReadAndLateReadCannotOverwriteNewTarget() async {
        let session = SimulatorInspectorSession()
        let gate = Gate()
        let old = load(session, first) {
            await gate.pause()
            return SimulatorInspectorState()
        }
        await gate.entered()
        let premature = session.apply(.motion(false), to: first, write: {}, didCommit: {})
        #expect(premature == nil)
        await load(session, second) { initial }?.value
        #expect(!session.isLoading)
        await session.apply(.motion(false), to: second, write: {}, didCommit: {})?.value
        gate.resume()
        await old?.value
        #expect(session.target == second)
        #expect(session.confirmed.appearance == .light)
        #expect(session.confirmed.reduceMotion == false)
    }

    @Test func editsRemainUnconfirmedUntilReceiptAndCommandsDoNotOverlap() async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        session.sizeDraft = .small
        session.sizeDraft = .extraSmall
        let gate = Gate()
        var commits = 0
        let firstWrite = session.apply(.contentSize(.extraSmall), to: first) {
            await gate.pause()
        } didCommit: { commits += 1 }
        await gate.entered()
        #expect(session.sizeDraft == nil)
        #expect(session.confirmed.contentSize == .large)
        #expect(session.pending == .contentSize(.extraSmall))
        let overlap = session.apply(.contentSize(.large), to: first, write: {}, didCommit: { commits += 1 })
        #expect(overlap == nil)
        let reload = load(session, first) { initial }
        #expect(reload == nil)
        gate.resume()
        await firstWrite?.value
        #expect(session.confirmed.contentSize == .extraSmall)
        #expect(commits == 1)
        await session.apply(.contentSize(.small), to: first, write: {}, didCommit: { commits += 1 })?.value
        #expect(session.confirmed.contentSize == .small)
        #expect(commits == 2)
    }

    @Test func failedUpdatesKeepLastReceiptAndRetryOriginalChange() async throws {
        let session = SimulatorInspectorSession()
        let changes: [SimulatorInspectorSession.Change] = [
            .appearance(.dark), .contentSize(.extraLarge), .contrast(true), .motion(false),
            .location("custom", "12,34"), .location("none", nil),
        ]
        for change in changes {
            await load(session, first) { initial }?.value
            await session.apply(.location("apple-park", nil), to: first, write: {}, didCommit: {})?.value
            session.locationDraft = "12,34"
            var commits = 0
            await session.apply(change, to: first) {
                throw CocoaError(.fileWriteUnknown)
            } didCommit: { commits += 1 }?.value
            let failure = try #require(session.failure)
            #expect(failure.change == change)
            #expect((failure.error as? CocoaError)?.code == .fileWriteUnknown)
            #expect(session.confirmed == initial)
            #expect(session.locationID == "apple-park")
            #expect(session.locationDraft == "12,34")
            #expect(session.pending == nil)
            #expect(commits == 0)
            await session.apply(failure.change, to: first, write: {}, didCommit: { commits += 1 })?.value
            #expect(commits == 1)
            #expect(session.failure == nil)
            if case .location(let id, _) = change {
                #expect(session.locationID == id)
                #expect(session.locationDraft == nil)
            } else {
                #expect(session.confirmed != initial)
            }
        }
    }

    @Test func editingAfterFailureRetiresOldLocationRetry() async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        session.locationDraft = "1,2"
        await session.apply(.location("custom", "1,2"), to: first) {
            throw CocoaError(.fileWriteUnknown)
        } didCommit: { Issue.record("Failed location committed") }?.value
        #expect(session.failure != nil)
        session.locationDraft = "3,4"
        #expect(session.failure == nil)
        #expect(session.locationID == nil)
    }

    @Test(arguments: [true, false], [true, false])
    func lateWriteCannotPublishAfterSwitchOrClose(fails: Bool, close: Bool) async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        let gate = Gate()
        var commits = 0
        let old = session.apply(.location("custom", "12,34"), to: first) {
            await gate.pause()
            if fails { throw CocoaError(.fileWriteUnknown) }
        } didCommit: { commits += 1 }
        await gate.entered()
        if close { session.close() }
        let target = close ? first : second
        await load(session, target) { initial }?.value
        let current = Gate()
        let next = session.apply(.appearance(.dark), to: target) {
            await current.pause()
        } didCommit: { commits += 1 }
        await current.entered()
        gate.resume()
        await old?.value
        #expect(session.pending == .appearance(.dark))
        #expect(session.locationID == nil)
        #expect(session.failure == nil)
        #expect(commits == 0)
        current.resume()
        await next?.value
        #expect(session.confirmed.appearance == .dark)
        #expect(commits == 1)
    }

}

extension SimulatorInspectorSessionTests {
    @Test func slowReadDoesNotHoldUpAnotherRowOrLocation() async {
        let session = SimulatorInspectorSession()
        let gate = Gate()
        let read = session.load(first, isCurrent: { true }, read: { publish in
            publish(.contrast, initial)
            await gate.pause()
            publish(.motion, initial)
        })
        await gate.entered()
        #expect(session.isLoading)
        #expect(session.waitingForFirstValue(.motion))
        #expect(!session.waitingForFirstValue(.contrast))
        await session.apply(.contrast(true), to: first, write: {}, didCommit: {})?.value
        await session.apply(.location("apple-park", nil), to: first, write: {}, didCommit: {})?.value
        #expect(session.confirmed.increaseContrast == true)
        #expect(session.locationID == "apple-park")
        gate.resume()
        await read?.value
        #expect(session.confirmed.reduceMotion == true)
        #expect(!session.isLoading)
        #expect(session.needsRead)
    }

    @Test func warmReopenIsEditableAndOldRefreshCannotUndoReceipt() async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        await session.apply(.location("apple-park", nil), to: first, write: {}, didCommit: {})?.value
        session.locationDraft = "unsubmitted"
        session.close()
        let gate = Gate()
        let read = session.load(first, isCurrent: { true }, read: { publish in
            await gate.pause()
            publish(.appearance, initial)
            publish(.contrast, SimulatorInspectorState())
            publish(.contentSize, SimulatorInspectorState(contentSize: .extraLarge))
        })
        #expect(session.isLoading)
        #expect(session.confirmed == initial)
        #expect(session.locationID == "apple-park")
        #expect(session.locationDraft == nil)
        await gate.entered()
        await session.apply(.appearance(.dark), to: first, write: {}, didCommit: {})?.value
        #expect(session.confirmed.appearance == .dark)
        gate.resume()
        await read?.value
        #expect(session.confirmed.appearance == .dark)
        #expect(session.confirmed.contentSize == .extraLarge)
        #expect(session.confirmed.increaseContrast == nil)
        #expect(session.confirmed.reduceMotion == nil)
        #expect(session.needsRead)
        #expect(!session.waitingForFirstValue(.contrast))
    }

    @Test func partialResultsPublishBeforeSlowestCommandFinishes() async {
        let session = SimulatorInspectorSession()
        let slow = Gate()
        let (results, continuation) = AsyncStream.makeStream(of: SimulatorInspectorField.self)
        let read = session.load(first, isCurrent: { true }, read: { publish in
            let sample = initial
            await SimulatorInspectorField.readAll { field, snapshot in
                publish(field, snapshot)
                continuation.yield(field)
            } read: { field in
                if field == .motion { await slow.pause() }
                return sample
            }
            continuation.finish()
        })
        await slow.entered()
        var received: Set<SimulatorInspectorField> = []
        for await field in results.prefix(3) { received.insert(field) }
        #expect(received == [.contrast, .contentSize, .appearance])
        #expect(session.confirmed.appearance == .light)
        #expect(session.waitingForFirstValue(.motion))
        slow.resume()
        await read?.value
        #expect(session.confirmed == initial)
    }

    @Test func customLocationAndClearSurviveOnlyConfirmedCommands() async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        await session.apply(.location("custom", "12,34"), to: first, write: {}, didCommit: {})?.value
        session.close()
        await load(session, first) { initial }?.value
        #expect(session.locationID == "custom")
        #expect(session.customLocationText == "12,34")
        await session.apply(.location("none", nil), to: first) {
            throw CocoaError(.fileWriteUnknown)
        } didCommit: { Issue.record("Failed clear committed") }?.value
        #expect(session.locationID == "custom")
        #expect(session.customLocationText == "12,34")
        await session.apply(.location("none", nil), to: first, write: {}, didCommit: {})?.value
        session.close()
        await load(session, first) { initial }?.value
        #expect(session.locationID == "none")
        #expect(session.customLocationText == nil)
    }

    @Test func dismissingDuringClearCannotRestoreOutdatedCoordinates() async {
        let session = SimulatorInspectorSession()
        await load(session, first) { initial }?.value
        await session.apply(.location("custom", "12,34"), to: first, write: {}, didCommit: {})?.value
        let gate = Gate()
        let clear = session.apply(.location("none", nil), to: first) {
            await gate.pause()
        } didCommit: { Issue.record("Late clear committed") }
        await gate.entered()
        session.close()
        await load(session, first) { initial }?.value
        gate.resume()
        await clear?.value
        #expect(session.locationID == nil)
        #expect(session.customLocationText == nil)
    }

    @Test func newDeviceSelectionBootOrAndroidSerialNeverInheritsValues() async {
        let session = SimulatorInspectorSession()
        let replaced = [
            second,
            SimulatorActionTarget(udid: android.udid, platform: "android", epoch: android.epoch + 1,
                                  session: android.session, androidSerial: android.androidSerial),
            SimulatorActionTarget(udid: android.udid, platform: "android", epoch: android.epoch,
                                  session: UUID(), androidSerial: android.androidSerial),
            SimulatorActionTarget(udid: android.udid, platform: "android", epoch: android.epoch,
                                  session: android.session, androidSerial: "emulator-5556"),
        ]
        for next in replaced {
            await load(session, android) { initial }?.value
            await session.apply(.location("apple-park", nil), to: android, write: {}, didCommit: {})?.value
            session.close()
            let read = load(session, next) { initial }
            #expect(session.confirmed == SimulatorInspectorState())
            #expect(session.locationID == nil)
            #expect(session.apply(.location("none", nil), to: android, write: {}, didCommit: {}) == nil)
            await read?.value
        }
    }

    @Test func androidAnimationWritesShareOneSettingAndPartialFailureIsUnknown() async {
        let session = SimulatorInspectorSession()
        await load(session, android) { initial }?.value
        await session.apply(.slowAnimations(true), to: android, write: {}, didCommit: {})?.value
        #expect(session.confirmed.slowAnimations == true)
        #expect(session.confirmed.reduceMotion == false)
        await session.apply(.motion(true), to: android, write: {}, didCommit: {})?.value
        #expect(session.confirmed.slowAnimations == false)
        #expect(session.confirmed.reduceMotion == true)
        await session.apply(.motion(false), to: android, write: {}, didCommit: {})?.value
        #expect(session.confirmed.slowAnimations == false)
        #expect(session.confirmed.reduceMotion == false)
        await session.apply(.slowAnimations(true), to: android) {
            throw CocoaError(.fileWriteUnknown)
        } didCommit: { Issue.record("Partial scale change committed") }?.value
        #expect(session.confirmed.slowAnimations == nil)
        #expect(session.confirmed.reduceMotion == nil)
        #expect(session.failure?.change == .slowAnimations(true))
    }

    @Test func androidRequiresThreeConsistentAnimationScales() {
        let transition = "transition_animation_scale="
        let window = "window_animation_scale="
        let animator = "animator_duration_scale="
        for scale in [0, 1, 5] {
            let text = "other=42\n\(transition)\(scale)\n\(animator)\(scale).0\n\(window)\(scale)"
            let result = AndroidEmulatorManager.inspectorState(.motion, text: text)
            #expect(result.reduceMotion == (scale == 0))
            #expect(result.slowAnimations == (scale == 5))
        }
        for suffix in ["", "\(animator)5", "\(animator)nan", "\(animator)0\n\(animator)0"] {
            let text = "\(transition)0\n\(window)0\n\(suffix)"
            let result = AndroidEmulatorManager.inspectorState(.motion, text: text)
            #expect(result.reduceMotion == nil)
            #expect(result.slowAnimations == nil)
        }
    }

    @Test func supersededRefreshCannotRepopulateNewerSnapshot() async {
        let session = SimulatorInspectorSession()
        let gate = Gate()
        let old = load(session, first) {
            await gate.pause()
            return initial
        }
        await gate.entered()
        let fresh = SimulatorInspectorState(appearance: .dark)
        await load(session, first) { fresh }?.value
        gate.resume()
        await old?.value
        #expect(session.confirmed == fresh)
        #expect(!session.isLoading)
    }

    @Test func changedSelectionBeforeReceiptDiscardsCacheAndStopsPendingWrite() async {
        let session = SimulatorInspectorSession()
        let gate = Gate()
        let current = Current()
        await session.load(first, isCurrent: { current.value }, read: { publish in
            publish(.appearance, initial)
        })?.value
        let write = session.apply(.location("apple-park", nil), to: first) {
            await gate.pause()
        } didCommit: { Issue.record("Stale selection accepted") }
        await gate.entered()
        current.value = false
        gate.resume()
        await write?.value
        #expect(session.target == nil)
        #expect(session.pending == nil)
        #expect(session.locationID == nil)
        #expect(session.confirmed == SimulatorInspectorState())
    }

    @MainActor
    private final class Current {
        var value = true
    }

    /// Deliberately ignore cancellation like a tool that has already started.
    @MainActor
    private final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var signal: CheckedContinuation<Void, Never>?

        func pause() async {
            await withCheckedContinuation {
                waiting = $0
                signal?.resume()
                signal = nil
            }
        }

        func entered() async {
            if waiting == nil { await withCheckedContinuation { signal = $0 } }
        }

        func resume() {
            waiting?.resume()
            waiting = nil
        }
    }
}
