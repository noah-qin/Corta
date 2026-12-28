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
    private let initial = SimulatorInspectorState(
        appearance: .light, contentSize: .large, increaseContrast: false, reduceMotion: true)

    @Test func partialReadDoesNotInventValuesOrBlockOtherSettings() async {
        let session = SimulatorInspectorSession()
        #expect(session.confirmed.appearance == nil)
        #expect(session.confirmed.contentSize == nil)
        #expect(session.confirmed.reduceMotion == nil)
        #expect(session.confirmed.increaseContrast == nil)
        var partial = initial
        partial.reduceMotion = nil
        await session.load("A") { partial }?.value
        #expect(session.needsRead)
        await session.apply(.contrast(true), to: "A", write: {}, didCommit: {})?.value
        #expect(session.confirmed.increaseContrast == true)
        #expect(session.confirmed.reduceMotion == nil)
        await session.load("A") { initial }?.value
        #expect(!session.needsRead)
    }

    @Test func writesWaitForReadAndLateReadCannotOverwriteNewTarget() async {
        let session = SimulatorInspectorSession()
        let gate = Gate()
        let old = session.load("A") {
            await gate.pause()
            return SimulatorInspectorState()
        }
        await gate.entered()
        let premature = session.apply(.motion(false), to: "A", write: {}, didCommit: {})
        #expect(premature == nil)
        await session.load("B") { initial }?.value
        #expect(!session.isLoading)
        await session.apply(.motion(false), to: "B", write: {}, didCommit: {})?.value
        gate.resume()
        await old?.value
        #expect(session.device == "B")
        #expect(session.confirmed.appearance == .light)
        #expect(session.confirmed.reduceMotion == false)
    }

    @Test func editsRemainUnconfirmedUntilReceiptAndCommandsDoNotOverlap() async {
        let session = SimulatorInspectorSession()
        await session.load("A") { initial }?.value
        session.sizeDraft = .small
        session.sizeDraft = .extraSmall
        let gate = Gate()
        var commits = 0
        let first = session.apply(.contentSize(.extraSmall), to: "A") {
            await gate.pause()
        } didCommit: { commits += 1 }
        await gate.entered()
        #expect(session.sizeDraft == nil)
        #expect(session.confirmed.contentSize == .large)
        #expect(session.pending == .contentSize(.extraSmall))
        let overlap = session.apply(.contentSize(.large), to: "A", write: {}, didCommit: { commits += 1 })
        #expect(overlap == nil)
        let reload = session.load("A") { initial }
        #expect(reload == nil)
        gate.resume()
        await first?.value
        #expect(session.confirmed.contentSize == .extraSmall)
        #expect(commits == 1)
        await session.apply(.contentSize(.small), to: "A", write: {}, didCommit: { commits += 1 })?.value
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
            await session.load("A") { initial }?.value
            await session.apply(.location("apple-park", nil), to: "A", write: {}, didCommit: {})?.value
            session.locationDraft = "12,34"
            var commits = 0
            await session.apply(change, to: "A") {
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
            await session.apply(failure.change, to: "A", write: {}, didCommit: { commits += 1 })?.value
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
        await session.load("A") { initial }?.value
        session.locationDraft = "1,2"
        await session.apply(.location("custom", "1,2"), to: "A") {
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
        await session.load("A") { initial }?.value
        let gate = Gate()
        var commits = 0
        let old = session.apply(.location("custom", "12,34"), to: "A") {
            await gate.pause()
            if fails { throw CocoaError(.fileWriteUnknown) }
        } didCommit: { commits += 1 }
        await gate.entered()
        if close { session.close() }
        let target = close ? "A" : "B"
        await session.load(target) { initial }?.value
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
