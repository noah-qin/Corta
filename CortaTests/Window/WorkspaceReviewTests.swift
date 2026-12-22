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
struct WorkspaceReviewTests {
    let root = URL(fileURLWithPath: "/private/tmp/Review-\(UUID())", isDirectory: true)
    var store: WorkspaceStore { WorkspaceStore(directory: root.appendingPathComponent("Data")) }
    let coordinator = WorkspaceCoordinator()
    let frame = CGRect(x: 8, y: 8, width: 1_080, height: 690)

    func folder(_ name: String) -> String {
        root.appendingPathComponent(name).path
    }

    func prepare() throws {
        for path in ["build", "CortaTerminal/Tests", "Docs"] {
            try PrivateFile.createDirectory(at: root.appendingPathComponent(path))
        }
        coordinator.install(store.load())
        coordinator.finishStartup()
    }

    func close(_ source: TerminalWindowController) {
        coordinator.detach(source)
        source.tabs.forEach { $0.split.teardown() }
        source.window?.close()
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func open(_ states: [WindowState], workspace: UUID? = nil) -> TerminalWindowController {
        let source = TerminalWindowController(setup: .init(restore: states[0], deferRestoredShellSpawn: true))
        source.restoreTabs(states.dropFirst(), selectedIndex: states.firstIndex { $0.isSelectedTab == true })
        if let workspace { #expect(coordinator.bind(workspace, to: source)) }
        source.showWindow(nil)
        return source
    }

    func development() async -> TerminalWindowController {
        var first = WindowState(
            frame: .init(frame),
            layout: .split(
                vertical: true, position: 0.5, first: .pane(directory: root.path, isFocused: true),
                second: .split(vertical: false, position: 0.5,
                               first: .pane(directory: folder("CortaTerminal")), second: .pane(directory: root.path))),
            isSelectedTab: true)
        first.customTabTitle = "Development"
        var docs = WindowState(
            frame: .init(frame), layout: .pane(directory: folder("Docs"), isFocused: true),
            isSelectedTab: false)
        docs.customTabTitle = "Docs"
        let source = open([first, docs])
        await waitUntil("four fresh shells") {
            source.tabs.flatMap { $0.split.panes }.filter(\.isOperable).count == 4
        }
        return source
    }

    func review(_ source: TerminalWindowController, _ mode: WorkspaceReview.Mode) async throws -> WorkspaceReview {
        let form = try #require(WorkspaceReview(source, mode: mode, coordinator: coordinator))
        await form.checkDirectories()
        return form
    }

    func save(_ source: TerminalWindowController) async throws -> Workspace {
        let form = try await review(source, .save)
        form.name = "  Dev  "
        return try await form.commit(to: store)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func selectiveUpdateKeepsTwoUnchangedAndOpensFiveConfirmedStarts() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        var closedSource = false
        defer { if !closedSource { close(source) } }
        let before = try await save(source)
        #expect(before.name == "Dev" && before.panes.count == 4)
        #expect(coordinator.owner(before.id) === source)
        let panes = source.tabs[0].split.panesInLayoutOrder
        _ = panes[0].session?.write(Array("cd build\n".utf8))
        _ = panes[1].session?.write(Array("cd Tests\n".utf8))
        await waitUntil("two temporary directory changes") {
            panes[0].workspaceProposal.directory == folder("build")
                && panes[1].workspaceProposal.directory == folder("CortaTerminal/Tests")
        }
        let debug = source.addTab(setup: .init(workingDirectory: folder("build")))
        debug.customTitle = "Debug"
        let form = try await review(source, .update)
        try #require(form.rows.count == 5)
        #expect(form.rows.filter(\.directoryChanged).count == 2)
        #expect(form.rows.filter(\.unchanged).count == 2)
        #expect(form.rows.filter(\.showInSummary).count == 3)
        #expect(form.rows[4].needsConfirmation && form.remaining == 1 && !form.canSave)
        #expect(form.rows[0].choice == .localDirectory(root.path))
        #expect(form.rows[1].choice == .localDirectory(folder("CortaTerminal")))
        #expect(store.load()[before.id] == before)
        form.rows[1].select(try #require(form.rows[1].current.start))
        form.rows[4].select(.localDirectory(root.path))
        #expect(form.canSave)
        _ = panes[1].session?.write(Array("cd ..\n".utf8))
        await waitUntil("cd during review") { panes[1].workspaceProposal.directory == folder("CortaTerminal") }
        let updated = try await form.commit(to: store)
        #expect(updated.id == before.id && updated.tabs.count == 3 && updated.selectedTabIndex == 2)
        #expect(updated.panes[1].start == .localDirectory(folder("CortaTerminal/Tests")))
        #expect(updated.panes.prefix(4).map(\.id) == before.panes.map(\.id))
        close(source)
        closedSource = true
        try FileManager.default.removeItem(atPath: folder("build"))
        let reopened = open(updated.manualStates(frame: frame), workspace: updated.id)
        defer { close(reopened) }
        let leaves = reopened.tabs.flatMap { $0.split.panesInLayoutOrder }
        await waitUntil("all five local panes start") { leaves.filter(\.isOperable).count == 5 }
        #expect(leaves.map(\.launchDirectory) == updated.panes.map(\.start.directory))
        #expect(leaves.allSatisfy { $0.pendingWorkspaceStart == nil })
        #expect(reopened.selectedTab?.customTitle == "Debug")
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func swapAndCrossTabMoveKeepTheOriginalIDsThroughRelaunch() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        var closedSource = false
        defer { if !closedSource { close(source) } }
        let split = source.tabs[0].split
        let selected = try #require(split.focusedPane)
        split.zoomFocusedPane()
        let saved = try await save(source)
        #expect(saved.tabs[0].layout.panes.count == 3 && split.zoomedPane === selected)
        #expect(selected.workspacePaneID == saved.panes[0].id)
        split.swapPaneRight(nil)
        // A restored pane can move from full height to half height before
        // its first frame. The toolbar badge must not constrain its grid.
        #expect(selected.terminalView.frame == selected.view.bounds)
        let firstReview = try await review(source, .update)
        #expect(firstReview.rows.filter(\.moved).count >= 2)
        split.moveFocusedPane(to: source.tabs[1])
        let id = try #require(selected.workspacePaneID)
        let layout = source.restorableStates
        close(source)
        closedSource = true
        let restored = WorkspaceRestore.resolve([layout], in: store.load(), live: [])
        let group = try #require(restored.first)
        let live = open(group.states, workspace: group.workspaceID)
        defer { close(live) }
        await waitUntil("the moved layout restores") { live.tabs.flatMap { $0.split.panes }.allSatisfy(\.isOperable) }
        let next = try await review(live, .update)
        let moved = try #require(next.rows.first { $0.id == id })
        #expect(moved.moved && moved.previous?.place.index == 0 && moved.place.index == 1)
        #expect(moved.saved == saved.panes[0].start && moved.choice == moved.saved)
        #expect(next.remaining == 0 && next.removed.isEmpty)
        #expect(store.load()[saved.id] == saved)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func staleTopologyOrSourceNeverWrites() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        var closedSource = false
        defer { if !closedSource { close(source) } }
        let first = try await review(source, .save)
        #expect(first.name == root.lastPathComponent)
        first.name = " \n "
        #expect(first.nameProblem != nil && !first.canSave)
        first.name = "开发"
        source.moveTab(from: 0, to: 1)
        await #expect(throws: WorkspaceReview.Problem.sourceChanged) { try await first.commit(to: store) }
        #expect(source.workspaceID == nil && store.load().records.isEmpty)
        // Moving the selected tab also moved the split layout to index 1.
        // Restore the original order before testing selection alone.
        source.moveTab(from: 1, to: 0)
        let focused = try await review(source, .save)
        source.selectTab(source.tabs[1])
        await #expect(throws: WorkspaceReview.Problem.sourceChanged) { try await focused.commit(to: store) }
        #expect(source.workspaceID == nil && store.load().records.isEmpty)
        source.selectTab(source.tabs[0])
        let paneFocus = try await review(source, .save)
        let split = source.tabs[0].split
        let other = try #require(split.panesInLayoutOrder.first { $0 !== split.focusedPane })
        split.takeFocus(other)
        await #expect(throws: WorkspaceReview.Problem.sourceChanged) { try await paneFocus.commit(to: store) }
        #expect(source.workspaceID == nil && store.load().records.isEmpty)
        let sized = try await review(source, .save)
        source.window?.setContentSize(NSSize(width: 900, height: 600))
        await #expect(throws: WorkspaceReview.Problem.sourceChanged) { try await sized.commit(to: store) }
        #expect(source.workspaceID == nil && store.load().records.isEmpty)
        let closed = try await review(source, .save)
        close(source)
        closedSource = true
        await #expect(throws: WorkspaceReview.Problem.sourceChanged) { try await closed.commit(to: store) }
        #expect(store.load().records.isEmpty)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func cancellationAndSaveAsFailuresNeverRebind() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let sessions = source.tabs.flatMap { $0.split.panes }.compactMap(\.session)
        let first = try await save(source)
        let original = store.load()
        let cancelled = try await review(source, .saveAs)
        cancelled.name = "DEV"
        #expect(cancelled.nameProblem != nil && !cancelled.canSave)
        cancelled.obsolete = true
        #expect(original == store.load())
        let copy = try await review(source, .saveAs)
        copy.name = "开发副本"
        var failing = store
        failing.prepare = { _ in ENOSPC }
        await #expect(throws: WorkspaceStore.Failure.writeFailed) { try await copy.commit(to: failing) }
        #expect(copy.canSave && copy.name == "开发副本")
        #expect(original == store.load() && coordinator.owner(first.id) === source)
        let result = try await copy.commit(to: store)
        #expect(coordinator.owner(first.id) == nil && coordinator.owner(result.id) === source)
        #expect(result.id != first.id && store.load()[first.id] == first)
        #expect(Set(result.panes.map(\.id)).isDisjoint(with: first.panes.map(\.id)))
        let after = source.tabs.flatMap { $0.split.panes }.compactMap(\.session)
        #expect(sessions.elementsEqual(after, by: { $0 === $1 }))
        let edit = try await review(source, .update)
        var external = store.load().records
        external[1].name = "External"
        let latest = try store.replace(external, reviewing: store.load())
        await #expect(throws: WorkspaceStore.Failure.stale) { try await edit.commit(to: store) }
        #expect(store.load() == latest && source.workspaceID == result.id)
        edit.explain(WorkspaceStore.Failure.duplicateName)
        #expect(edit.errorMessage == L10n.text("workspace.duplicateName"))
    }
}
