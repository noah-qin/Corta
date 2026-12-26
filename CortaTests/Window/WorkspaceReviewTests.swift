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
@Suite(.serialized, .workspaceKeysSerialized)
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
        let edit = try await review(source, .saveAs)
        edit.name = "另一个副本"
        var external = store.load().records
        external[1].name = "External"
        let latest = try store.replace(external, reviewing: store.load())
        await #expect(throws: WorkspaceStore.Failure.stale) { try await edit.commit(to: store) }
        #expect(store.load() == latest && source.workspaceID == result.id)
        edit.explain(WorkspaceStore.Failure.duplicateName)
        #expect(edit.errorMessage == L10n.text("workspace.duplicateName"))
    }
}
