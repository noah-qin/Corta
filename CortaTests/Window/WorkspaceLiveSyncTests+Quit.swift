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

import AppKit
import Testing

@testable import Corta

extension WorkspaceLiveSyncTests {
    @Test func quitFlushesSuspendedOwnerAndAttachedSheet() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let first = try openFixture("Dev", in: coordinator)
        let second = try openFixture("Other", in: coordinator)
        let window = try #require(first.window)
        let sheet = NSPanel()
        window.beginSheet(sheet, completionHandler: nil)
        defer {
            window.endSheet(sheet)
            coordinator.resumeAutoSave()
            close(first, coordinator: coordinator)
            close(second, coordinator: coordinator)
        }
        #expect(window.attachedSheet === sheet)
        first.tabs[0].customTitle = "Sheet"
        coordinator.scheduleAutoSave(for: first)
        coordinator.suspendAutoSave()
        second.tabs[0].customTitle = "Paused"
        coordinator.scheduleAutoSave(for: second)
        #expect(coordinator.deferredAutoSaves.count == 2)
        let batch = coordinator.flushAllAutoSaves()
        #expect(batch.requested == 2)
        #expect(batch.writes.count == 2)
        #expect(coordinator.deferredAutoSaves.isEmpty)
        let result = await batch.result(until: .now() + 5)
        #expect(result == .saved)
        #expect(store.load().records.map { $0.tabs[0].customTitle } == ["Sheet", "Paused"])
    }

    @Test func quitTimesOutThenObservesWriteFromClosedWindow() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let coordinator = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        coordinator.finishStartup()
        let source = try openFixture("Dev", in: coordinator)
        source.tabs[0].customTitle = "Final"
        coordinator.flushAutoSave(for: source, reason: .close)
        close(source, coordinator: coordinator)
        await waitUntil("final save writing") { gate.isWriting }
        let batch = coordinator.flushAllAutoSaves()
        #expect(batch.requested == 1)
        #expect(batch.writes.first?.state == .queued)
        let timeout = await batch.result(until: .now())
        #expect(timeout == .timedOut)
        #expect(store.load().records.first?.tabs.first?.customTitle == "A")
        gate.resume()
        let saved = await batch.result(until: .now() + 5)
        #expect(saved == .saved)
        #expect(batch.writes.first?.state == .saved)
        #expect(store.load().records.first?.tabs.first?.customTitle == "Final")
    }

    @Test func quitReportsTimeoutBehindSupersededWrite() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let coordinator = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        coordinator.finishStartup()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        source.tabs[0].customTitle = "B"
        coordinator.flushAutoSave(for: source)
        await waitUntil("earlier write blocked") { gate.isWriting }
        source.tabs[0].customTitle = "A"

        let app = AppDelegate(workspaces: coordinator)
        app.layoutPersistenceSuspended = true
        var feedback: WorkspaceQuitSave.Outcome?
        var replies: [Bool] = []
        let response = app.beginTerminationSave(timeout: .seconds(0), confirmFailure: { outcome in
            feedback = outcome
            return false
        }, reply: { replies.append($0) })
        #expect(response == .terminateLater)
        await waitUntil("quit timeout reported") { !replies.isEmpty }
        #expect(feedback == .timedOut)
        #expect(!app.isTerminating)
        gate.resume()
        await drainWorkspaceWrites()
        #expect(replies == [false])
        #expect(store.load().records.first?.tabs.first?.customTitle == "A")
    }

    @Test func unchangedQuitChecksDiskWithoutOverwritingAnotherLayout() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        var external = try #require(coordinator.snapshot.records.first)
        external.tabs[0].customTitle = "External"
        let changed = try store.replace([external], reviewing: coordinator.snapshot)
        let batch = coordinator.flushAllAutoSaves()
        let outcome = await batch.result(until: .now() + 5)
        #expect(outcome == .failed)
        #expect(batch.writes.first?.state == .failed)
        #expect(store.load() == changed)
    }

    @Test func quitWaitsForBusyQueueWithoutBlockingReview() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        // WorkspaceReview.commit checks its live source on the main queue.
        WorkspaceStore.writeQueue.async {
            DispatchQueue.main.sync { MainActor.assertIsolated() }
        }
        source.tabs[0].customTitle = "Final"
        let app = AppDelegate(workspaces: coordinator)
        app.layoutPersistenceSuspended = true
        var reply: Bool?
        let response = app.beginTerminationSave(confirmFailure: { _ in
            Issue.record("Unexpected failure")
            return false
        }, reply: { reply = $0 })
        #expect(response == .terminateLater)
        #expect(reply == nil)
        await waitUntil("quit reply after workspace save") { reply != nil }
        #expect(reply == true)
        #expect(store.load().records.first?.tabs.first?.customTitle == "Final")
    }

    @Test func quitReportsCaptureAndWriteFailures() async throws {
        defer { clean() }
        var failing = store
        failing.prepare = { _ in EIO }
        let coordinator = WorkspaceCoordinator(store: failing)
        coordinator.finishStartup()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        source.tabs[0].customTitle = String(repeating: "x", count: 1025)
        let invalid = coordinator.flushAllAutoSaves()
        #expect(invalid.requested == 1)
        #expect(invalid.writes.isEmpty)
        let failure = await invalid.result(until: .now() + 5)
        #expect(failure == .failed)

        source.tabs[0].customTitle = "Final"
        let app = AppDelegate(workspaces: coordinator)
        app.layoutPersistenceSuspended = true
        var feedback: WorkspaceQuitSave.Outcome?
        var reply: Bool?
        let response = app.beginTerminationSave(confirmFailure: { outcome in
            feedback = outcome
            return false
        }, reply: { reply = $0 })
        #expect(response == .terminateLater)
        await waitUntil("cancelled quit after failed write") { reply != nil }
        #expect(feedback == .failed)
        #expect(reply == false)
        #expect(!app.isTerminating)
        #expect(!app.isAskingToTerminate)
        #expect(coordinator.autoSaveSuspensionCount == 0)
        #expect(store.load().records.first?.tabs.first?.customTitle == "A")
    }
}
