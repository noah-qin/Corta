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
import Synchronization
import Testing

@testable import Corta

extension WorkspaceLiveSyncTests {
    /// Hold the first temporary file open, before the final revision check.
    final class WriteGate: Sendable {
        private enum Phase { case ready, writing, timedOut, released }
        private let phase = Mutex(Phase.ready)
        private let release = DispatchSemaphore(value: 0)
        var isWriting: Bool { phase.withLock { $0 == .writing || $0 == .timedOut } }

        func blockFirstWrite(in store: WorkspaceStore) -> WorkspaceStore {
            var blocked = store
            blocked.prepare = { [self] descriptor in
                let first = phase.withLock { state in
                    guard state == .ready else { return false }
                    state = .writing
                    return true
                }
                // Match waitUntil's CI budget. The main actor may still be
                // waiting to observe this write while the disk queue is idle.
                if first, release.wait(timeout: .now() + .seconds(15 * testTimeoutScale)) == .timedOut {
                    let expired = phase.withLock { state in
                        guard state == .writing else { return false }
                        state = .timedOut
                        return true
                    }
                    if expired { return EIO }
                }
                return store.prepare(descriptor)
            }
            return blocked
        }

        func resume(sourceLocation: SourceLocation = #_sourceLocation) {
            let previous = phase.withLock { state in
                defer { state = .released }
                return state
            }
            if previous == .writing { release.signal() }
            // The disk queue has no Swift Testing context. Attribute failures
            // to the owning test, including its deferred cleanup path.
            if previous == .timedOut {
                Issue.record("Write gate was never released", sourceLocation: sourceLocation)
            }
        }
    }

    func openFixture(_ name: String, in coordinator: WorkspaceCoordinator) throws -> TerminalWindowController {
        let record = Workspace(
            name: name, size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "A", layout: .pane(WorkspacePane(
                isFocused: true, start: .manualRemote(fallbackDirectory: nil))))],
            selectedTabIndex: 0)
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        // Account for AppKit clamping the initial frame to the display.
        let initial = try #require(WorkspaceLiveSync.capture(source, previous: record))
        let records = coordinator.snapshot.records.map { $0.id == record.id ? initial.record : $0 }
        coordinator.install(try store.replace(records, reviewing: coordinator.snapshot))
        // The clamped fixture is the initial layout for this binding.
        try #require(coordinator.bind(record.id, to: source))
        return source
    }

    @Test func liveEditsCannotOverwriteAnExternalLayoutEvenAfterRefresh() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        let id = try #require(source.workspaceID)
        var external = try #require(coordinator.snapshot[id])
        external.tabs[0].customTitle = "External"
        let changed = try store.replace([external], reviewing: coordinator.snapshot)

        source.tabs[0].customTitle = "Local"
        await flush(source, coordinator: coordinator)
        #expect(store.load() == changed)
        await coordinator.refreshFromDisk()
        source.tabs[0].customTitle = "Another edit"
        let batch = coordinator.flushAllAutoSaves()
        let result = await batch.result(until: .now() + 5)
        #expect(result == .failed)
        #expect(store.load() == changed)
    }

    @Test func liveEditsPreserveAnExternalWorkspaceRename() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        let id = try #require(source.workspaceID)
        var renamed = try #require(coordinator.snapshot[id])
        renamed.name = "Renamed"
        _ = try store.replace([renamed], reviewing: coordinator.snapshot)
        source.tabs[0].customTitle = "Local"
        await flush(source, coordinator: coordinator)
        #expect(store.load()[id]?.name == "Renamed")
        #expect(store.load()[id]?.tabs.first?.customTitle == "Local")
    }

    @Test func closeRestoresOriginalLayoutBehindBlockedWrite() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let coordinator = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        coordinator.finishStartup()
        let app = AppDelegate(workspaces: coordinator)
        defer { withExtendedLifetime(app) {} }
        app.layoutPersistenceSuspended = true
        let source = try openFixture("Dev", in: coordinator)
        app.track(source)
        let id = try #require(source.workspaceID)
        let original = try #require(coordinator.snapshot[id])
        source.tabs[0].customTitle = "B"
        coordinator.flushAutoSave(for: source)
        await waitUntil("B writing its temporary file") { gate.isWriting }

        source.tabs[0].customTitle = "A"
        #expect(WorkspaceLiveSync.capture(source, previous: original)?.record == original)
        source.window?.close()
        #expect(coordinator.owner(id) == nil)
        gate.resume()
        await drainWorkspaceWrites()

        #expect(coordinator.snapshot[id] == original)
        let disk = try #require(store.load()[id])
        #expect(disk == original)
        let reopened = open(disk.manualStates(frame: frame), coordinator: coordinator, workspace: id)
        defer { close(reopened, coordinator: coordinator) }
        #expect(reopened.tabs[0].customTitle == "A")
        #expect(reopened.tabs[0].split.focusedPane?.pendingWorkspaceStart == original.panes[0].start)
    }

    func drainWorkspaceWrites() async {
        await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    @Test func consecutiveWritesAreOrderedPerWorkspace() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let coordinator = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        coordinator.finishStartup()
        let first = try openFixture("Dev", in: coordinator)
        let second = try openFixture("Search", in: coordinator)
        defer {
            close(first, coordinator: coordinator)
            close(second, coordinator: coordinator)
        }
        let firstID = try #require(first.workspaceID)
        let secondID = try #require(second.workspaceID)
        first.tabs[0].customTitle = "B"
        coordinator.flushAutoSave(for: first)
        await waitUntil("first workspace writing") { gate.isWriting }
        second.tabs[0].customTitle = "Other"
        coordinator.flushAutoSave(for: second)
        for title in ["C", "D", "A"] {
            first.tabs[0].customTitle = title
            coordinator.flushAutoSave(for: first)
        }
        gate.resume()
        await drainWorkspaceWrites()
        let disk = store.load()
        #expect(disk[firstID]?.tabs.first?.customTitle == "A")
        #expect(disk[secondID]?.tabs.first?.customTitle == "Other")
        await waitUntil("both writes reflected in memory") { coordinator.snapshot == disk }
    }

    @Test func failedWriteDoesNotStampOrSuppressRetry() async throws {
        defer { clean() }
        let fail = Mutex(true)
        var failing = store
        failing.prepare = { [store] descriptor in
            fail.withLock { $0 } ? EIO : store.prepare(descriptor)
        }
        let coordinator = WorkspaceCoordinator(store: failing)
        coordinator.finishStartup()
        let source = try openFixture("Dev", in: coordinator)
        defer { close(source, coordinator: coordinator) }
        let id = try #require(source.workspaceID)
        let original = coordinator.snapshot
        source.tabs[0].workspaceTabID = nil
        source.tabs[0].customTitle = "B"
        await flush(source, coordinator: coordinator)
        #expect(source.tabs[0].workspaceTabID == nil)
        #expect(coordinator.snapshot == original)
        #expect(store.load() == original)
        fail.withLock { $0 = false }
        await flush(source, coordinator: coordinator)
        #expect(store.load()[id]?.tabs.first?.customTitle == "B")
        #expect(coordinator.snapshot == store.load())
        #expect(source.tabs[0].workspaceTabID == coordinator.snapshot[id]?.tabs.first?.id)
    }
}
