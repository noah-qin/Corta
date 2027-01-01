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

extension WorkspaceDirectoryTests {
    @Test func mergeChoicesCoverAllFourOwnershipCombinations() throws {
        let manager = try registry()
        let ordinary = open(first, manager, ordinary: true)
        let scratch = open(second, manager, ordinary: true)
        let dev = open(first, manager)
        let search = open(second, manager)
        defer { finish(ordinary, scratch, dev, search) }
        let all = [ordinary, scratch, dev, search]
        #expect(WorkspaceMerge(receiver: ordinary, windows: [ordinary, scratch])?.choices == [.all])
        let mixed = try #require(WorkspaceMerge(receiver: ordinary, windows: all))
        #expect(mixed.choices == [.ordinaryOnly, .cancel, .all])
        #expect(WorkspaceMerge(receiver: ordinary, windows: [dev, search])?.choices == [.cancel, .all])
        #expect(WorkspaceMerge(receiver: ordinary, windows: [search])?.choices == [.cancel, .all])
        #expect(WorkspaceMerge(receiver: dev, windows: all)?.choices == [.cancel, .all])
        #expect(WorkspaceMerge(receiver: dev, windows: [scratch])?.choices == [.cancel, .all])
        let alert = mixed.alert(options: mixed.choices)
        #expect(alert.buttons.first?.title == L10n.text("workspace.ordinaryOnly"))
        #expect(alert.window.defaultButtonCell === alert.buttons.first?.cell)
        #expect(alert.buttons.first?.keyEquivalent == "\r")
        #expect(alert.informativeText.contains(L10n.text("workspace.mergeOrdinarySingle")))
        #expect(alert.messageText.contains("3") && alert.informativeText.contains("Dev"))
        #expect(alert.informativeText.contains("Search"))
        let bound = try #require(WorkspaceMerge(receiver: dev, windows: all))
        let confirmation = bound.alert(options: bound.choices)
        #expect(confirmation.buttons.first?.title == L10n.text("common.cancel"))
        #expect(confirmation.window.defaultButtonCell === confirmation.buttons.first?.cell)
        #expect(confirmation.buttons.first?.keyEquivalent == "\r")
        #expect(confirmation.buttons.last?.keyEquivalent != "\r")
        let single = try #require(WorkspaceMerge(receiver: ordinary, windows: [search]))
        let solo = single.alert(options: single.choices)
        #expect(solo.messageText == L10n.format("workspace.mergeSingleTitle", L10n.text("workspace.thisWindow")))
        #expect(solo.window.defaultButtonCell?.title == L10n.text("common.cancel"))
        #expect(solo.buttons.count == 2 && solo.buttons.last?.keyEquivalent != "\r")
        #expect(confirmation.messageText.contains("Dev") && confirmation.informativeText.contains("Search"))
        let original = ordinary.selectedTab
        #expect(!ordinary.completeMerge(mixed, choice: .cancel, windows: all))
        #expect(ordinary.tabs.count == 1 && scratch.tabs.count == 1)
        #expect(ordinary.completeMerge(mixed, choice: .ordinaryOnly, windows: all))
        #expect(ordinary.tabs.count == 2 && ordinary.selectedTab === original && scratch.tabs.isEmpty)
        #expect(manager.owner(first.id) === dev && manager.owner(second.id) === search)
    }

    @Test func longWorkspaceNamesRemainReadableWithoutPushingActionsOffScreen() throws {
        let record = Self.workspace(String(repeating: "Development ", count: 26) + "Docs")
        let manager = try registry([record])
        let owner = open(record, manager)
        let receiver = open(first, manager, ordinary: true)
        defer { finish(owner, receiver) }
        let plan = try #require(WorkspaceMerge(receiver: receiver, windows: [owner]))
        let alert = plan.alert(options: plan.choices)
        let scroll = try #require(alert.accessoryView as? NSScrollView)
        let names = try #require(scroll.documentView as? NSTextView)
        #expect(names.string.contains(record.name) && !names.isEditable)
        #expect(scroll.hasVerticalScroller && scroll.frame.height <= 160)
        #expect(alert.window.defaultButtonCell?.title == L10n.text("common.cancel"))
    }

    @Test func rejectedTabTransfersAndStaleMergeLeaveOwnersIntact() throws {
        let manager = try registry()
        let source = open(first, manager)
        let receiver = open(second, manager)
        let state = third.manualStates(frame: CGRect(x: 0, y: 0, width: 920, height: 580))[0]
        let hidden = TerminalWindowController(setup: .init(
            isPrivate: true, restore: state, deferRestoredShellSpawn: true))
        defer { finish(source, receiver, hidden) }
        let tab = try #require(source.selectedTab)
        let destination = try #require(receiver.selectedTab)
        let plan = try #require(WorkspaceMerge(receiver: receiver, windows: [source, hidden]))
        #expect(plan.sources.map(\.window) == [ObjectIdentifier(source)])
        hidden.take(tab, from: source, at: 0)
        #expect(hidden.tabs.count == 1 && source.selectedTab === tab)
        receiver.isConfirmingWorkspaceClose = true
        receiver.take(tab, from: source, at: 0)
        receiver.isConfirmingWorkspaceClose = false
        #expect(source.tabs.count == 1 && tab.controller === source)
        #expect(receiver.tabs.count == 1 && receiver.selectedTab === destination)

        let newcomer = open(third, manager, ordinary: true)
        defer {
            for tab in newcomer.tabs { tab.split.teardown() }
            newcomer.window?.close()
        }
        #expect(!receiver.completeMerge(plan, choice: .all, windows: [source, hidden, newcomer]))
        #expect(manager.owner(first.id) === source && manager.owner(second.id) === receiver)
        #expect(receiver.selectedTab === destination && source.selectedTab === tab)
        #expect(newcomer.tabs.count == 1)
    }

    @Test func aBusyOrChangedSourceRequiresANewDecision() throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        let ordinary = open(third, manager, ordinary: true)
        defer { finish(dev, search, ordinary) }
        let all = [dev, search, ordinary]
        let before = try #require(WorkspaceMerge(receiver: dev, windows: all))
        dev.isConfirmingWorkspaceClose = true
        #expect(WorkspaceMerge(receiver: dev, windows: all) == nil)
        #expect(!dev.completeMerge(before, choice: .all, windows: all))
        dev.isConfirmingWorkspaceClose = false
        search.isConfirmingWorkspaceClose = true
        let reduced = try #require(WorkspaceMerge(receiver: dev, windows: all))
        #expect(reduced.skipped.map(\.name) == ["Search"] && reduced.sources.count == 1)
        #expect(reduced.skippedMessage.contains("Search") && reduced.choices == [.cancel, .all])
        #expect(!dev.completeMerge(before, choice: .all, windows: all))
        search.isConfirmingWorkspaceClose = false
        #expect(!dev.completeMerge(reduced, choice: .all, windows: all))
        #expect(manager.bind(third.id, to: search))
        #expect(!dev.completeMerge(before, choice: .all, windows: all))
        #expect(manager.bind(second.id, to: search))
        let states = first.manualStates(frame: CGRect(x: 0, y: 0, width: 920, height: 580))
        search.addTab(setup: .init(restore: states[0], deferRestoredShellSpawn: true), select: false)
        #expect(!dev.completeMerge(before, choice: .all, windows: all))
        #expect(search.tabs.count == 2 && dev.tabs.count == 1)
    }

    @Test func mergingPendingCardsKeepsTheReceiverAndBothSavedLayouts() throws {
        let manager = try registry()
        let saved = manager.snapshot
        let dev = open(first, manager)
        let search = open(second, manager)
        let scratch = open(third, manager, ordinary: true)
        defer { finish(dev, search, scratch) }
        let receiver = try #require(dev.selectedTab)
        let tab = try #require(search.selectedTab)
        let pane = try #require(tab.split.focusedPane)
        let original = try #require(pane.pendingWorkspaceStart)
        let all = [dev, search, scratch]
        let plan = try #require(WorkspaceMerge(receiver: dev, windows: all))
        #expect(dev.completeMerge(plan, choice: .all, windows: all))
        #expect(dev.tabs.count == 3 && dev.selectedTab === receiver && dev.workspaceID == first.id)
        #expect(manager.owner(second.id) == nil && manager.action(second.id, from: dev) == .open)
        #expect(manager.snapshot == saved && store.load() == saved)
        #expect(tab.controller === dev && tab.split.focusedPane === pane)
        #expect(tab.isWorkspaceImport && tab.workspaceTabID == nil && pane.isWorkspaceImport)
        #expect(pane.pendingWorkspaceStart == original && pane.workspacePaneID == nil && pane.session == nil)
        #expect(AgentDirectory.breadcrumb(for: pane).hasPrefix("Dev › Build › "))
        let group = DispatchGroup()
        manager.flushAutoSave(for: dev, completion: group)
        #expect(group.wait(timeout: .now() + .seconds(5)) == .success)
        let updated = store.load()
        #expect(updated[first.id]?.tabs.count == 3)
        #expect(updated[first.id]?.tabs[1].layout.panes.first?.start == original)
        #expect(updated[second.id] == saved[second.id])
    }

    @Test func waitingTargetsFollowTheirPaneAcrossRenameAndMergeWithoutRedirecting() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        defer { finish(dev, search) }
        let current = try #require(dev.selectedTab?.split.focusedPane)
        let tab = try #require(search.selectedTab)
        let moving = try #require(tab.split.focusedPane)
        let currentID = current.taskNotifier.paneID
        let targetID = moving.taskNotifier.paneID
        var queue = WaitingPaneQueue()
        queue.update(targetID, blocked: true, at: .now)
        queue.update(currentID, blocked: true, at: .now)
        let selected = try #require(queue.next(after: currentID, agentStatus: true))
        #expect(selected == targetID && AgentDirectory.pane(withID: selected) === moving)
        #expect(AgentDirectory.breadcrumb(for: moving).hasPrefix("Search › Build › "))
        try await manager.apply(.rename(second.id, "Index"), reviewing: manager.snapshot)
        #expect(AgentDirectory.breadcrumb(for: moving).hasPrefix("Index › Build › "))
        tab.customTitle = "Test"
        #expect(AgentDirectory.breadcrumb(for: moving).hasPrefix("Index › Test › "))
        tab.customTitle = "Build"
        let plan = try #require(WorkspaceMerge(receiver: dev, windows: [dev, search]))
        #expect(dev.completeMerge(plan, choice: .all, windows: [dev, search]))
        #expect(AgentDirectory.breadcrumb(for: current) == AgentDirectory.breadcrumb(for: moving))
        let original = AgentDirectory.breadcrumb(for: current, forFailure: true)
        let moved = AgentDirectory.breadcrumb(for: moving, forFailure: true)
        #expect(original != moved)
        #expect(original.contains(L10n.format("workspace.tab", 1)))
        #expect(moved.contains(L10n.format("workspace.tab", 2)))
        #expect(AgentDirectory.pane(withID: selected)?.splitController?.tab === tab)
        #expect(queue.next(after: selected, agentStatus: true) == currentID)
        dev.closeTab(tab)
        #expect(AgentDirectory.pane(withID: selected) == nil)
        #expect(AgentDirectory.pane(withID: currentID) === current)
    }

    @Test func tearOffAndLastTabDropKeepTheSameTabAndDetachTheEmptyWindow() throws {
        let manager = try registry()
        let saved = manager.snapshot
        let dev = open(first, manager)
        let search = open(second, manager)
        var torn: TerminalWindowController?
        defer { finish(dev, search, torn) }
        let firstTab = try #require(dev.selectedTab)
        let moving = try #require(search.selectedTab)
        let pane = try #require(moving.split.focusedPane)
        let identifier = pane.taskNotifier.paneID
        #expect(search.moveToNewWindow(moving) == nil && search.workspaceID == second.id)
        dev.take(moving, from: search, at: 0)
        #expect(search.tabs.isEmpty && manager.owner(second.id) == nil)
        #expect(dev.selectedTab === firstTab && dev.tabs.first === moving)
        #expect(moving.split.focusedPane === pane && pane.taskNotifier.paneID == identifier)
        #expect(moving.workspaceTabID == nil && pane.isWorkspaceImport)
        torn = dev.moveToNewWindow(moving)
        let scratch = try #require(torn)
        #expect(scratch.workspaceID == nil && scratch.selectedTab === moving)
        #expect(dev.tabs.count == 1 && dev.workspaceID == first.id)
        #expect(pane.pendingWorkspaceStart != nil && pane.session == nil && pane.taskNotifier.paneID == identifier)
        #expect(AgentDirectory.breadcrumb(for: pane).hasPrefix("Build › "))
        #expect(manager.snapshot == saved && store.load() == saved)
    }

    @Test func mergePlanEnforcesSingleWindowAndPrivateGroupIsolation() throws {
        let manager = try registry()
        let ordinary = open(first, manager, ordinary: true)
        let dev = open(first, manager)
        let state = third.manualStates(frame: CGRect(x: 0, y: 0, width: 920, height: 580))[0]
        let privateA = TerminalWindowController(setup: .init(
            isPrivate: true, restore: state, deferRestoredShellSpawn: true))
        let privateB = TerminalWindowController(setup: .init(
            isPrivate: true, restore: state, deferRestoredShellSpawn: true))
        defer { finish(ordinary, dev, privateA, privateB) }

        let single = try #require(WorkspaceMerge(receiver: ordinary, windows: [ordinary]))
        #expect(single.sources.isEmpty && single.skipped.isEmpty && single.choices == [.cancel])
        #expect(!ordinary.completeMerge(single, choice: .cancel, windows: [ordinary]))

        let soloPrivate = try #require(WorkspaceMerge(receiver: privateA, windows: [privateA, ordinary, dev]))
        #expect(soloPrivate.sources.isEmpty && soloPrivate.choices == [.cancel])

        let privateGroup = try #require(
            WorkspaceMerge(receiver: privateA, windows: [privateA, privateB, ordinary, dev]))
        #expect(privateGroup.sources.map(\.window) == [ObjectIdentifier(privateB)])
        #expect(privateGroup.choices == [.all])

        let ordinaryWithPrivates = try #require(
            WorkspaceMerge(receiver: ordinary, windows: [ordinary, privateA, privateB]))
        #expect(ordinaryWithPrivates.sources.isEmpty && ordinaryWithPrivates.choices == [.cancel])

        let ordinaryTab = try #require(ordinary.selectedTab)
        let privateTab = try #require(privateA.selectedTab)
        privateA.take(ordinaryTab, from: ordinary, at: 0)
        ordinary.take(privateTab, from: privateA, at: 0)
        #expect(ordinary.tabs.map(\.id) == [ordinaryTab.id])
        #expect(privateA.tabs.map(\.id) == [privateTab.id])
        #expect(privateA.restorableStates.isEmpty && privateB.restorableStates.isEmpty)
    }
}
