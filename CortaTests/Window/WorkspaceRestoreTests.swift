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
import CortaTerminal
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct WorkspaceRestoreTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID())")
    private let frame = WindowState.Frame(NSRect(x: 2, y: 3, width: 960, height: 610))

    private func example() -> Workspace {
        let remote = WorkspacePane(isFocused: false, start: .manualRemote(fallbackDirectory: "/tmp"))
        let preset = WorkspacePane(isFocused: false, start: .manualPreset(fallbackDirectory: nil))
        let local = WorkspacePane(isFocused: true, start: .localDirectory("/tmp"))
        let tree = WorkspaceLayout.split(
            vertical: true, position: 0.5, first: .pane(local),
            second: .split(vertical: false, position: 0.4, first: .pane(remote), second: .pane(preset)))
        return Workspace(name: "Dev", size: .init(width: frame.width, height: frame.height),
                         tabs: [WorkspaceTab(layout: tree)], selectedTabIndex: 0)
    }

    private func pending(_ record: Workspace) -> WindowState {
        let layout = record.tabs[0].layout.manualLayout.mapPanes { leaf in
            guard case .pane(_, _, let focused, _, var slot) = leaf else { return leaf }
            slot?.startsLocalShell = false
            return .pane(directory: nil, isFocused: focused, workspace: slot)
        }
        var state = WindowState(frame: frame, layout: layout)
        state.workspaceID = record.id
        state.workspaceTabID = record.tabs[0].id
        return state
    }

    private func library(_ record: Workspace) throws -> WorkspaceStore.Snapshot {
        let store = WorkspaceStore(directory: directory)
        return try store.replace([record], reviewing: store.load())
    }

    @Test func conflictResolutionIsIndependentOfOrder() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let snapshot = try library(record)
        let claimed = pending(record)
        var other = claimed
        other.workspaceID = UUID()
        var ordinary = claimed
        ordinary.workspaceID = nil
        for groups in [[[claimed], [claimed]], [[other, claimed]], [[ordinary, claimed]], [[other]]] {
            let answer = WorkspaceRestore.resolve(groups, in: snapshot, live: [])
            #expect(answer.allSatisfy { $0.workspaceID == nil })
            for tab in answer.flatMap(\.states) {
                #expect(tab.workspaceID == nil && tab.workspaceTabID == nil)
                #expect(tab.layout.workspacePaneIDs.isEmpty)
                #expect(tab.layout.firstWorkspaceSlot?.pending == .localDirectory("/tmp"))
            }
        }
        let live = WorkspaceRestore.resolve([[claimed]], in: snapshot, live: [record.id])
        #expect(live.first?.workspaceID == nil)
        let unique = WorkspaceRestore.resolve([[claimed]], in: snapshot, live: [])
        #expect(unique.first?.states.first == claimed)
        let duplicate = WorkspaceRestore.resolve([[claimed, claimed]], in: snapshot, live: [])
        #expect(duplicate.first?.workspaceID == record.id)
        #expect(duplicate[0].states.allSatisfy { $0.workspaceTabID == nil && $0.layout.workspacePaneIDs.isEmpty })
    }

    @Test(arguments: [false, true])
    func pendingCardsSurviveTwoRealRebuildsAndRemoval(restoreSSH: Bool) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        var snapshot = try library(record)
        let store = SessionRestore(directory: directory, storesSSHDestinations: restoreSSH)
        store.save([pending(record)])
        for round in 1...2 {
            let groups = WorkspaceRestore.resolve(
                AppDelegate.restoredWindows(store.load()), in: snapshot, live: [])
            let group = try #require(groups.first)
            let state = try #require(group.states.first)
            let controller = TerminalWindowController(setup: .init(
                restore: state, directoriesChecked: true, deferRestoredShellSpawn: true))
            defer {
                for tab in controller.tabs { tab.split.teardown() }
                controller.window?.close()
            }
            controller.workspaceID = group.workspaceID
            controller.restoreTabs(group.states.dropFirst(), selectedIndex: 0)
            let split = try #require(controller.selectedTab?.split)
            let panes = split.panesInLayoutOrder
            #expect(panes.compactMap(\.pendingWorkspaceStart) == record.panes.map(\.start))
            #expect(panes.allSatisfy { $0.session == nil && $0.preset == nil && !$0.startsWorkspaceShell })
            #expect(panes.allSatisfy { $0.keyboardTarget != nil })
            #expect(controller.workspaceID == (round == 1 ? record.id : nil))
            if round == 1 { split.zoomFocusedPane() }
            store.save(controller.restorableStates)
            snapshot = try WorkspaceStore(directory: directory).replace([], reviewing: snapshot)
        }
        let last = try #require(store.load().first)
        #expect(last.workspaceID == nil && last.layout.workspacePaneIDs.isEmpty)
        #expect(last.layout.firstWorkspaceSlot?.pending == .localDirectory("/tmp"))
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!raw.contains("launcher") && !raw.contains("presetName"))
        #expect(raw.components(separatedBy: "pendingWorkspaceStart").count == 4)
        store.beginRestore()
        store.clear()
        #expect(!store.previousRestoreFailed && store.load().isEmpty)
        #expect(WorkspaceStore(directory: directory).load() == snapshot)
    }

    @Test func queuedOpensJoinAndAClosedWindowNeedsAFreshDecision() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let coordinator = WorkspaceCoordinator()
        var requests: [WorkspaceCoordinator.Request] = []
        coordinator.present = { _, token in requests.append(token) }
        for _ in 0..<8 { coordinator.request(record.id) }
        coordinator.install(try library(record))
        #expect(requests.isEmpty)
        coordinator.finishStartup()
        for _ in 0..<8 { coordinator.request(record.id) }
        #expect(requests.count == 1)
        let first = try #require(requests.first)
        #expect(!coordinator.complete(first, with: nil))
        coordinator.request(record.id)
        let cancelled = try #require(requests.last)
        coordinator.cancel(record.id)
        coordinator.request(record.id)
        #expect(requests.count == 3)
        let current = try #require(requests.last)
        let window = TerminalWindowController(setup: .init(restore: pending(record)))
        defer {
            window.tabs.forEach { $0.split.teardown() }
            window.window?.close()
        }
        #expect(!coordinator.complete(cancelled, with: window))
        #expect(coordinator.complete(current, with: window))
        window.isConfirmingWorkspaceClose = true
        coordinator.request(record.id)
        #expect(coordinator.owner(record.id) === window && requests.count == 3)
        window.isConfirmingWorkspaceClose = false
        coordinator.detach(window)
        #expect(coordinator.owner(record.id) == nil && requests.count == 3)
        coordinator.request(record.id)
        #expect(requests.count == 4)
        coordinator.install(.init())
        #expect(!coordinator.isOpening(record.id))
        coordinator.request(record.id)
        #expect(requests.count == 4)
    }

    @Test func startupBindsBeforeDrainingAndRejectsDuplicateOwner() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let coordinator = WorkspaceCoordinator()
        coordinator.install(try library(record))
        coordinator.present = { _, _ in Issue.record("unexpected new window") }
        coordinator.request(record.id)
        let windows = (0..<2).map { _ in TerminalWindowController(setup: .init(restore: pending(record))) }
        defer {
            for window in windows {
                window.tabs.forEach { $0.split.teardown() }
                window.window?.close()
            }
        }
        #expect(coordinator.bind(record.id, to: windows[0]))
        #expect(!coordinator.bind(record.id, to: windows[1]))
        coordinator.finishStartup()
        coordinator.finishStartup()
        #expect(coordinator.owner(record.id) === windows[0])
        #expect(!coordinator.isOpening(record.id))
    }

    @Test func startupQueueWaitsThenHonoursARemovedWorkspace() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let coordinator = WorkspaceCoordinator()
        var requests: [WorkspaceCoordinator.Request] = []
        coordinator.present = { _, token in requests.append(token) }
        coordinator.request(record.id)
        #expect(requests.isEmpty && coordinator.isOpening(record.id))
        coordinator.install(.failed(.timeout))
        coordinator.finishStartup()
        #expect(requests.isEmpty)
        coordinator.install(try library(record))
        coordinator.request(record.id)
        #expect(requests.count == 1)
        coordinator.install(.init())
        coordinator.request(record.id)
        #expect(requests.count == 1)
    }

    @Test func unreadableStoreKeepsAUniqueRestoredClaim() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let claimed = pending(record)
        let unread = WorkspaceStore.Snapshot.failed(.unreadable)
        let kept = WorkspaceRestore.resolve([[claimed]], in: unread, live: [])
        #expect(kept.first?.workspaceID == record.id)
        #expect(kept.first?.states.first?.workspaceTabID == record.tabs[0].id)
        #expect(kept.first?.states.first?.layout.workspacePaneIDs.isEmpty == false)
        #expect(kept.first?.states.first?.layout.firstWorkspaceSlot?.pending == .localDirectory("/tmp"))

        let deleted = WorkspaceRestore.resolve([[claimed]], in: .init(), live: [])
        #expect(deleted.first?.workspaceID == nil)
        #expect(deleted.first?.states.first?.workspaceTabID == nil)
        #expect(deleted.first?.states.first?.layout.workspacePaneIDs.isEmpty == true)
        #expect(deleted.first?.states.first?.layout.firstWorkspaceSlot?.pending == .localDirectory("/tmp"))
    }

    @Test func missingDirectoryRepairKeepsPendingWorkspaceIntent() {
        let slot = WorkspaceSlot(id: UUID(), pending: .localDirectory("/no/such/workspace-dir"))
        let layout = PaneLayout.pane(
            directory: "/no/such/workspace-dir", workspace: slot)
        let repaired = layout.validated().droppingMissingDirectories()
        #expect(repaired.firstDirectory == nil)
        #expect(repaired.firstWorkspaceSlot?.pending == .localDirectory("/no/such/workspace-dir"))
        #expect(repaired.firstWorkspaceSlot?.id == slot.id)
    }

    @Test func unreadableAndPartialSnapshotsNeverDetachBoundOwners() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let record = example()
        let other = Workspace(
            name: "Other", size: record.size,
            tabs: [WorkspaceTab(layout: .pane(.init(isFocused: true, start: .localDirectory("/tmp"))))],
            selectedTabIndex: 0)
        let coordinator = WorkspaceCoordinator()
        coordinator.install(try library(record))
        let window = TerminalWindowController(setup: .init(restore: pending(record)))
        defer {
            window.tabs.forEach { $0.split.teardown() }
            window.window?.close()
        }
        #expect(coordinator.bind(record.id, to: window))

        coordinator.install(.failed(.unreadable))
        #expect(coordinator.owner(record.id) === window)
        #expect(window.workspaceID == record.id)

        let goodJSON = String(decoding: try JSONEncoder().encode(other), as: UTF8.self)
        let partialJSON = #"{"version":1,"workspaces":[\#(goodJSON),null]}"#
        let store = WorkspaceStore(directory: directory)
        try PrivateFile.write(Data(partialJSON.utf8), to: store.fileURL)
        let partial = store.load()
        #expect(!partial.records.isEmpty && !partial.problems.isEmpty && !partial.canRejectMissingClaims)
        coordinator.install(partial)
        #expect(coordinator.owner(record.id) === window)
        #expect(window.workspaceID == record.id)

        coordinator.install(.init())
        #expect(coordinator.owner(record.id) == nil)
        #expect(window.workspaceID == nil)
    }

    @Test func restoreArchiveCapsDecodedEntries() throws {
        let state = pending(example())
        let item = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        let array = "[" + Array(repeating: item, count: RestoreArchive.maximumStates + 2).joined(separator: ",") + "]"
        let archive = try JSONDecoder().decode(RestoreArchive.self, from: Data(array.utf8))
        #expect(archive.states.count == RestoreArchive.maximumStates)
        #expect(archive.hasUnsupportedState)
    }
}
