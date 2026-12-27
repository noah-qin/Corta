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

extension WorkspaceDirectoryTests {
    @Test func renameKeepsIDsAndUpdatesTitleAndTheOnlyAgentBreadcrumb() async throws {
        let manager = try registry()
        let source = open(first, manager)
        defer { finish(source) }
        let tab = try #require(source.selectedTab)
        let pane = try #require(tab.split.focusedPane)
        let previousID = pane.taskNotifier.paneID
        let saved = manager.snapshot
        let row = try #require(manager.items(from: nil).first { $0.id == first.id })
        source.showWindow(nil)
        #expect(AgentDirectory.breadcrumb(for: pane) == "Dev › Build › \(L10n.format("workspace.pane", 1))")
        tab.customTitle = nil
        #expect(
            AgentDirectory.breadcrumb(for: pane)
                == "Dev › \(L10n.format("workspace.tab", 1)) › \(L10n.format("workspace.pane", 1))")
        tab.customTitle = "Build"
        manager.didInstall = { [weak source] in source?.updateWorkspaceToolbar(hasRecords: $0) }
        try await manager.apply(.rename(first.id, "  Corta tools  "), reviewing: saved)
        #expect(manager.snapshot[first.id]?.name == "Corta tools" && store.load() == manager.snapshot)
        #expect(manager.snapshot[first.id]?.tabs == first.tabs && manager.owner(first.id) === source)
        #expect(manager.items(from: nil).first?.record.name == "Corta tools")
        #expect(!manager.accepts(row, from: nil) && source.window?.title.hasPrefix("Corta tools — ") == true)
        #expect(source.workspaceButton?.toolTip?.contains("Corta tools") == true)
        tab.customTitle = "Tests"
        #expect(AgentDirectory.breadcrumb(for: pane).hasPrefix("Corta tools › Tests › "))
        #expect(pane.taskNotifier.paneID == previousID)
        await #expect(throws: WorkspaceStore.Failure.duplicateName) {
            try await manager.apply(.rename(first.id, "sEArch"), reviewing: manager.snapshot)
        }
        await #expect(throws: WorkspaceStore.Failure.invalid) {
            try await manager.apply(.rename(first.id, "a\nb"), reviewing: manager.snapshot)
        }
        #expect(store.load() == manager.snapshot && manager.snapshot[first.id]?.name == "Corta tools")
    }

    @Test func removingAndClearingKeepCardWindowsAndIgnoreOldRestoreBindings() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        defer { finish(dev, search) }
        let oldStates = first.manualStates(frame: CGRect(x: 0, y: 0, width: 900, height: 520))
        let previous = manager.snapshot
        let devPane = try #require(dev.selectedTab?.split.focusedPane)
        let searchPane = try #require(search.selectedTab?.split.focusedPane)
        let pending = try #require(devPane.pendingWorkspaceStart)
        let unrelated = store.directory.appendingPathComponent("ordinary-restore")
        try Data("untouched".utf8).write(to: unrelated)
        try await manager.apply(.remove(first.id), reviewing: previous)
        #expect(dev.workspaceID == nil && manager.snapshot.records.count == 2)
        #expect(dev.selectedTab?.split.focusedPane === devPane && devPane.pendingWorkspaceStart == pending)
        #expect(devPane.workspacePaneID == nil && devPane.session == nil)
        #expect(AgentDirectory.breadcrumb(for: devPane).hasPrefix("Build › "))
        let resolved = WorkspaceRestore.resolve([oldStates], in: store.load(), live: [])
        #expect(resolved.first?.workspaceID == nil && resolved.first?.states.first?.workspaceID == nil)
        await #expect(throws: WorkspaceStore.Failure.stale) {
            try await manager.apply(.clear(Set(previous.records.map(\.id))), reviewing: previous)
        }
        await #expect(throws: WorkspaceStore.Failure.stale) {
            try await manager.apply(.clear([second.id]), reviewing: manager.snapshot)
        }
        #expect(manager.snapshot.records.count == 2 && search.workspaceID == second.id)
        try await manager.apply(.clear([second.id, third.id]), reviewing: manager.snapshot)
        #expect(manager.snapshot.records.isEmpty && store.load().records.isEmpty && manager.recent.isEmpty)
        #expect(search.workspaceID == nil && search.selectedTab?.split.focusedPane === searchPane)
        #expect(searchPane.pendingWorkspaceStart == pending && searchPane.session == nil)
        #expect(try Data(contentsOf: unrelated) == Data("untouched".utf8))
    }

    @Test func failuresKeepOwnersNamesAndCountsAndExternalSavesSurvive() async throws {
        let initial = try registry().snapshot
        var failing = store
        failing.prepare = { _ in ENOSPC }
        let manager = WorkspaceCoordinator(store: failing)
        manager.install(initial)
        manager.finishStartup()
        let source = open(first, manager)
        defer { finish(source) }
        let edits: [WorkspaceCoordinator.Edit] = [
            .rename(first.id, "Updated"), .remove(first.id), .clear(Set(initial.records.map(\.id))),
        ]
        for edit in edits {
            await #expect(throws: WorkspaceStore.Failure.writeFailed) {
                try await manager.apply(edit, reviewing: initial)
            }
            #expect(manager.owner(first.id) === source && source.workspaceName == "Dev")
            #expect(manager.snapshot == initial && store.load() == initial)
        }
        let other = WorkspaceCoordinator(store: store)
        other.install(initial)
        let updated = try store.replace(initial.records + [Self.workspace("Added")], reviewing: initial)
        await #expect(throws: WorkspaceStore.Failure.stale) {
            try await other.apply(.clear(Set(initial.records.map(\.id))), reviewing: initial)
        }
        #expect(store.load() == updated && other.snapshot == initial)
        await other.refreshFromDisk()
        #expect(other.snapshot == updated)
    }

    private func renameHistory(_ manager: WorkspaceCoordinator) -> UndoManager {
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(id: first.id, expected: "Lab", restore: first.name,
                                           in: undo, using: manager)
        undo.endUndoGrouping()
        return undo
    }

    @Test func failedRenameUndoLeavesNoRedoAndAllowsAnotherRename() async throws {
        defer { finish() }
        let seed = try registry([first])
        try await seed.apply(.rename(first.id, "Lab"), reviewing: seed.snapshot)
        var failing = store
        let fail = Mutex(true)
        failing.prepare = { [store] descriptor in
            fail.withLock { $0 } ? ENOSPC : store.prepare(descriptor)
        }
        let manager = WorkspaceCoordinator(store: failing)
        manager.install(seed.snapshot)
        manager.finishStartup()
        let undo = renameHistory(manager)
        undo.undo()
        await waitUntil("failed undo finished") { manager.autoSaveSuspensionCount == 0 }
        #expect(!undo.canRedo)
        #expect(manager.snapshot == seed.snapshot && store.load() == seed.snapshot)
        fail.withLock { $0 = false }
        try await manager.apply(.rename(first.id, "Retry"), reviewing: manager.snapshot)
        #expect(store.load() == manager.snapshot && manager.snapshot[first.id]?.name == "Retry")
    }

    @Test func externalRenameDuringUndoRefreshesTheOwnerWithoutLeavingRedo() async throws {
        let seed = try registry([first])
        try await seed.apply(.rename(first.id, "Later"), reviewing: seed.snapshot)
        let external = seed.snapshot
        let bytes = try Data(contentsOf: store.fileURL)
        try await seed.apply(.rename(first.id, "Lab"), reviewing: seed.snapshot)
        let gate = WorkspaceLiveSyncTests.WriteGate()
        let manager = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        manager.install(seed.snapshot)
        manager.finishStartup()
        let source = open(first, manager)
        defer { finish(source) }
        defer { gate.resume() }
        let undo = renameHistory(manager)
        undo.undo()
        await waitUntil("undo reached temporary file") { gate.isWriting }
        #expect(manager.autoSaveSuspensionCount == 1)
        // Simulate a non-cooperating external writer before the final revision check.
        try bytes.write(to: store.fileURL, options: .atomic)
        gate.resume()
        await waitUntil("undo refreshed from disk") { manager.autoSaveSuspensionCount == 0 }
        #expect(!undo.canRedo)
        #expect(manager.snapshot == external && store.load() == external)
        #expect(source.workspaceName == "Later")
        #expect(manager.items(from: nil).first?.record.name == "Later")
    }

    @Test func destructiveChangesNeverDefaultToRemoval() throws {
        for clear in [false, true] {
            let alert = WorkspaceManagement.confirmation(title: "Layout", detail: "Dev", clear: clear)
            let cancel = try #require(alert.buttons.first)
            let remove = try #require(alert.buttons.last)
            #expect(cancel.title == L10n.text("common.cancel") && cancel.keyEquivalent == "\u{1B}")
            #expect(remove.keyEquivalent.isEmpty && remove.hasDestructiveAction)
            #expect(alert.window.defaultButtonCell == nil)
            #expect(alert.window.initialFirstResponder === cancel)
        }
    }

    @Test func narrowToolbarReservesSpaceAndKeepsTheFullNameAccessible() throws {
        let longName = String(repeating: "测试 Narrow ", count: 12) + "Workspace"
        let saved = Self.workspace(longName)
        let manager = try registry([saved])
        let source = open(saved, manager, ordinary: true)
        defer { finish(source) }
        let window = try #require(source.window)
        let toolbar = try #require(window.toolbar)
        source.updateWorkspaceToolbar(hasRecords: false)
        #expect(toolbar.items.contains { $0.itemIdentifier == .cortaWorkspace })
        let button = try #require(source.workspaceButton)
        #expect(button.isCompact && button.toolTip == L10n.text("workspace.group"))
        #expect(button.accessibilityLabel() == L10n.text("workspace.group"))
        source.updateWorkspaceToolbar(hasRecords: true)
        #expect(button.isCompact && button.accessibilityLabel() == L10n.text("workspace.toolbarLabel"))
        #expect(manager.bind(saved.id, to: source))
        let split = try #require(source.selectedTab?.split)
        let pane = try #require(split.focusedPane)
        var configuration = Configuration()
        configuration.inputSourceIndicator = .always
        configuration.inputSourceIndicatorPosition = .toolbar
        split.placeInputSourceIndicator(from: pane, configuration: configuration)
        let items = toolbar.items.map(\.itemIdentifier)
        #expect(items.prefix(4).elementsEqual([.cortaTabs, .cortaWorkspace, .cortaConnect, .cortaNewTab]))
        #expect(items.contains(.cortaInputSource))
        button.update(name: saved.name, windowWidth: 530, badge: true)
        #expect(button.isCompact && button.accessibilityLabel()?.contains(longName) == true)
        button.update(name: saved.name, windowWidth: 1_100, badge: true)
        #expect(!button.isCompact && button.toolTip?.contains(longName) == true)
        #expect(source.tabStrip.constraints.contains {
            $0.firstAttribute == .width && $0.relation == .greaterThanOrEqual && $0.constant == 160
        })
    }
}
