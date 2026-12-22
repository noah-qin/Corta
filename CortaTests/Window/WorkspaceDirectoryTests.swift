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

@MainActor
@Suite(.serialized)
struct WorkspaceDirectoryTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Corta-Browser-\(UUID())")
    let first = Self.workspace("Dev")
    let second = Self.workspace("Search")
    let third = Self.workspace("Ship")

    static func workspace(_ name: String, paths: [String] = []) -> Workspace {
        let starts: [WorkspacePaneStart] = paths.isEmpty
            ? [.manualRemote(fallbackDirectory: nil)] : paths.map(WorkspacePaneStart.localDirectory)
        let tabs = starts.map {
            WorkspaceTab(customTitle: "Build", layout: .pane(WorkspacePane(isFocused: true, start: $0)))
        }
        return Workspace(name: name, size: .init(width: 930, height: 552), tabs: tabs, selectedTabIndex: 0)
    }

    var store: WorkspaceStore { WorkspaceStore(directory: folder) }

    func registry(_ records: [Workspace]? = nil) throws -> WorkspaceCoordinator {
        let manager = WorkspaceCoordinator(store: store)
        manager.install(try store.replace(records ?? [first, second, third], reviewing: .init()))
        manager.finishStartup()
        return manager
    }

    func open(_ item: Workspace, _ manager: WorkspaceCoordinator, ordinary: Bool = false) -> TerminalWindowController {
        let states = item.manualStates(frame: CGRect(x: 7, y: 8, width: 930, height: 552))
        let window = TerminalWindowController(setup: .init(restore: states[0], deferRestoredShellSpawn: true))
        window.restoreTabs(states.dropFirst(), selectedIndex: item.selectedTabIndex)
        if !ordinary {
            #expect(manager.bind(item.id, to: window))
        } else {
            for tab in window.tabs { tab.clearWorkspaceIdentity() }
            window.updateWorkspaceToolbar(hasRecords: !manager.snapshot.records.isEmpty)
        }
        return window
    }

    func finish(_ windows: TerminalWindowController?...) {
        for window in windows.compactMap({ $0 }) {
            window.workspaceCoordinator?.detach(window)
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func shortestUniqueSuffixesAndLayoutsSharingARoot() throws {
        defer { finish() }
        let paths = (1...9).map { "/projects/opt-0\($0)/Corta" }
        let shared = Self.workspace("Corta", paths: [paths[2], "/projects/opt-03/Docs"])
        let records = paths.enumerated().map { Self.workspace("Corta-\($0.offset)", paths: [$0.element]) } + [shared]
        let manager = try registry(records)
        let items = manager.items(from: nil)
        #expect(items.count == 10 && items.map(\.id).first == shared.id)
        for index in paths.indices {
            #expect(items.first { $0.id == records[index].id }?.subtitle == "opt-0\(index + 1) / Corta")
        }
        let sharedRow = try #require(items.first { $0.id == shared.id })
        #expect(sharedRow.subtitle == "opt-03 / Corta  +1")
        #expect(sharedRow.paths == [paths[2], "/projects/opt-03/Docs"])
        #expect(sharedRow.matches("opt-03/docs") && sharedRow.matches("projects corta"))
        #expect(!sharedRow.label(unavailable: false).contains("/projects"))
        let short = WorkspacePaths.subtitles(["/", "/Corta", "/a/Corta", "/b/a/Corta", "/Corta"])
        #expect(short["/"] == "/" && short["/Corta"] == "/ Corta" && short["/a/Corta"] == "/ a / Corta")
    }

    @Test func subtitleDeduplicatesMatchingWorkspaceNameAndBasename() throws {
        defer { finish() }
        let home = NSHomeDirectory()
        let homeProject = Self.workspace("Corta", paths: [home + "/Developer/personal/Corta"])
        let multiProject = Self.workspace("App", paths: [home + "/work/App", home + "/work/Docs"])
        let manager = try registry([homeProject, multiProject])
        let items = manager.items(from: nil)
        #expect(items.first { $0.id == homeProject.id }?.subtitle == "~/Developer/personal/Corta")
        #expect(items.first { $0.id == multiProject.id }?.subtitle == "~/work/App  +1")

        let caseFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Corta-Browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: caseFolder) }
        let caseStore = WorkspaceStore(directory: caseFolder)
        let caseManager = WorkspaceCoordinator(store: caseStore)
        caseManager.install(try caseStore.replace(
            [Self.workspace("corta", paths: ["/opt/repos/Corta"])], reviewing: .init()))
        caseManager.finishStartup()
        #expect(caseManager.items(from: nil).first?.subtitle == "/opt/repos/Corta")
    }

    @Test func groupedSelectionIsStableThroughRenamesCloseAndReordering() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        let ship = open(third, manager)
        defer { finish(dev, search, ship) }
        for controller in [search, ship, dev] { manager.activate(controller) }
        let model = WorkspaceSelection()
        model.reset(manager.items(from: dev))
        #expect(model.rows.map(\.action) == [.focus, .focus, .current])
        #expect(model.rows.map(\.record.name) == ["Ship", "Search", "Dev"])
        #expect(model.current?.id == third.id)
        model.move(1)
        manager.activate(search)
        model.refresh(manager.items(from: dev))
        #expect(model.current?.id == second.id && model.rows.first?.id == second.id)
        let whenOpen = try #require(model.current)
        var started = [UUID]()
        manager.present = { record, _ in started.append(record.id) }
        search.isConfirmingWorkspaceClose = true
        #expect(!manager.choose(whenOpen, from: dev))
        model.refresh(manager.items(from: dev))
        #expect(model.current?.action == .closing)
        let closing = try #require(model.current)
        #expect(manager.choose(closing, from: dev))
        search.isConfirmingWorkspaceClose = false
        #expect(manager.owner(second.id) === search && !manager.choose(closing, from: dev))
        manager.detach(search)
        model.refresh(manager.items(from: dev))
        #expect(model.current?.action == .open && model.current?.id == second.id)
        #expect(!manager.choose(whenOpen, from: dev) && !manager.choose(closing, from: dev))
        let explicit = try #require(model.current)
        #expect(started.isEmpty && manager.choose(explicit, from: dev))
        model.refresh(manager.items(from: dev))
        let inFlight = try #require(model.current)
        #expect(inFlight.action == .opening && manager.choose(inFlight, from: dev) && started == [second.id])
        try await manager.apply(.remove(second.id), reviewing: manager.snapshot)
        model.refresh(manager.items(from: dev))
        #expect(model.current == nil && !manager.isOpening(second.id))
        #expect(!manager.choose(inFlight, from: dev) && started == [second.id])
    }

    @Test func emptyQueryNeverSelectsAClosedItemAndExactMatchesWinInPlace() throws {
        let devTools = Self.workspace("Dev Tools")
        let manager = try registry([second, first, devTools])
        let model = WorkspaceSelection()
        model.reset([])
        #expect(model.current == nil)
        model.reset(manager.items(from: nil))
        #expect(model.rows.map(\.record.name) == ["Dev", "Dev Tools", "Search"] && model.current == nil)
        model.move(-1)
        #expect(model.current?.record == second)
        model.search("   ")
        #expect(model.current == nil)
        let tools = open(devTools, manager)
        defer { finish(tools) }
        model.reset(manager.items(from: tools))
        #expect(model.current?.action == .current)
        model.search("DEV")
        #expect(model.rows.map(\.id) == [devTools.id, first.id] && model.current?.record == first)
        model.search("No Such Project")
        #expect(model.current == nil && model.rows.isEmpty)
    }

    @Test func previousUsesRealActivationAndSkipsOrdinaryAndClosingWindows() throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        let scratch = open(third, manager, ordinary: true)
        defer { finish(dev, search, scratch) }
        manager.present = { _, _ in Issue.record("Previous must not open a workspace") }
        manager.activate(dev)
        manager.activate(search)
        #expect(manager.previous(from: search) == first.id)
        #expect(manager.focusOpen(first.id))
        manager.activate(dev)
        #expect(manager.previous(from: dev) == second.id)
        manager.activate(search)
        manager.activate(scratch)
        #expect(manager.previous(from: scratch) == second.id)
        search.isConfirmingWorkspaceClose = true
        #expect(manager.previous(from: scratch) == first.id && manager.previous(from: dev) == nil)
        manager.detach(dev)
        #expect(manager.previous(from: scratch) == nil)
        search.isConfirmingWorkspaceClose = false
        #expect(manager.previous(from: search) == nil)
        manager.detach(search)
        #expect(manager.previous(from: nil) == nil && manager.recent.isEmpty)
        #expect(!manager.focusOpen(first.id) && !manager.focusOpen(second.id))
    }

    @Test func paletteMatchesPathsKeepsAgentRowsAndRejectsAStaleClick() throws {
        let item = Self.workspace("Corta", paths: ["/scratch/synthetic-893/Corta"])
        let other = Self.workspace("Corta Beta", paths: ["/scratch/synthetic-893/Tools"])
        let manager = try registry([item, other])
        defer { finish() }
        let agent = AgentDirectory.Entry(id: UUID(), title: "Corta · waiting")
        let model = CommandPaletteModel(agents: { [agent] }, paneMoveTargets: { [] })
        var ran = [WorkspaceItem]()
        model.onWorkspace = { ran.append($0) }
        model.workspacesChanged(manager.items(from: nil))
        #expect(!model.rows.contains { if case .workspace = $0 { true } else { false } })
        #expect(model.rows.contains { $0.command == .switchWorkspace })
        model.query = "Corta"
        #expect(model.rows.contains(.agent(agent)))
        #expect(model.selectedRowID == "workspace-" + item.id.uuidString)
        model.runSelected()
        #expect(ran.map(\.id) == [item.id])
        model.query = "synthetic-893"
        let selected = try #require(model.rows.first { $0.id == model.selectedRowID })
        model.workspacesChanged(manager.items(from: nil).filter { $0.id != item.id })
        model.rebuildAgentSection()
        #expect(model.selectedRowID == nil)
        model.run(selected)
        model.runSelected()
        #expect(ran.count == 1)
        model.moveSelection(by: 1)
        model.runSelected()
        #expect(ran.map(\.id) == [item.id, other.id])
        model.query = ""
        #expect(model.selectedCommand != nil)
        let row = try #require(manager.items(from: nil).first { $0.id == item.id })
        #expect(row.label(unavailable: true).contains(L10n.text("workspace.checkFolder")))
    }

    @Test func uncheckedFoldersDoNotRaiseAMissingStartHint() {
        let id = first.id
        let starts = [id: ["/scratch/synthetic-timeout/Corta"]]
        let incomplete = WorkspaceReview.StartProbe(available: [], checked: [])
        #expect(WorkspaceReview.unavailableIDs(starts: starts, probe: incomplete).isEmpty)
        let missing = WorkspaceReview.StartProbe(available: [], checked: ["/scratch/synthetic-timeout/Corta"])
        #expect(WorkspaceReview.unavailableIDs(starts: starts, probe: missing) == [id])
    }

    @Test func markedTextOnAnyInputClientOwnsSwitcherAndPaletteKeys() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        text.setMarkedText(
            "kaifa", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: 0, length: 0))
        #expect(text.hasMarkedText())
        #expect(WorkspaceKeys.isComposing(text))
        #expect(!WorkspaceKeys.isComposing(nil))
    }

    @Test func fileMenuHidesSaveActionsThatDoNotApply() throws {
        let app = try #require(NSApp.delegate as? AppDelegate)
        let menu = try #require(app.fileMenu)
        app.hideWorkspaceFileItems(in: menu)
        let save = try #require(menu.items.first { $0.action == TerminalCommand.saveWorkspace.action })
        let update = try #require(menu.items.first { $0.action == TerminalCommand.updateWorkspace.action })
        let saveAs = try #require(menu.items.first { $0.action == TerminalCommand.saveWorkspaceAs.action })
        let source = NSApp.keyWindow?.windowController as? TerminalWindowController
        if source == nil {
            #expect(save.isHidden && update.isHidden && saveAs.isHidden)
        } else if source?.workspaceID == nil {
            #expect(!save.isHidden && update.isHidden && saveAs.isHidden)
        } else {
            #expect(save.isHidden && !update.isHidden && !saveAs.isHidden)
        }
    }
}
