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
import CortaSFTP
import SwiftUI
import Testing
@testable import Corta

@MainActor
struct NativeControlsTests {
    @Test func compositionOwnsCandidateNavigationAndReturn() {
        let editor = NSTextView()
        let field = NSSearchField()
        var moves = [Int]()
        let search = CommandSearchField(
            text: .constant(""), prompt: "", size: 13,
            move: { moves.append($0) }, submit: { moves.append(2) }, cancel: { moves.append(0) })
        let coordinator = search.makeCoordinator()
        let commands = [
            #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)),
            #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)),
        ]
        editor.setMarkedText("中文", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        for command in commands {
            #expect(!coordinator.control(field, textView: editor, doCommandBy: command))
        }
        #expect(moves.isEmpty)
        editor.unmarkText()
        for command in commands {
            #expect(coordinator.control(field, textView: editor, doCommandBy: command))
        }
        #expect(moves == [-1, 1, 2, 0])
    }

    private final class Navigation: NSPathControl {
        var index = -1
        override var clickedPathItem: NSPathControlItem? {
            pathItems.indices.contains(index) ? pathItems[index] : nil
        }
    }

    @Test func pathControlNavigatesOnlyToAncestors() {
        var chosen = [String]()
        let path = WorkspacePathControl(path: "/tmp/developer/中文") { chosen.append($0) }
        let coordinator = path.makeCoordinator()
        let control = Navigation()
        control.target = coordinator
        control.action = #selector(WorkspacePathControl.Coordinator.choose(_:))
        path.updateItems(in: control, coordinator: coordinator)
        for index in [-1, 0, 2, 3, 4] {
            control.index = index
            #expect(control.sendAction(control.action, to: coordinator))
        }
        let trailing = WorkspacePathControl(path: "/tmp/developer/中文/") { chosen.append($0) }
        trailing.updateItems(in: control, coordinator: coordinator)
        #expect(control.pathItems.map { $0.title } == ["/", "tmp", "developer", "中文"])
        control.isEnabled = false
        control.index = 2
        coordinator.choose(control)
        #expect(chosen == ["/", "/tmp/developer", "/tmp/developer/中文"])
    }

    @Test func settingsUndoAndRedoRespectExternalWrites() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file)
        let manager = UndoManager()
        manager.groupsByEvent = false
        let original = store.configuration.fontSize
        manager.beginUndoGrouping()
        #expect(store.update(undoManager: manager) { $0.fontSize = 19 })
        manager.endUndoGrouping()
        manager.undo()
        #expect(store.configuration.fontSize == original)
        manager.redo()
        #expect(store.configuration.fontSize == 19)
        let other = ConfigurationStore(fileURL: file)
        #expect(other.update(undoManager: nil) { $0.fontSize = 21 })
        manager.undo()
        #expect(store.configuration.fontSize == 21)
        #expect(store.lastWriteError != nil)
        #expect(!manager.canRedo)
    }

    @Test func iconsDoNotEnqueueAnExport() throws {
        let model = SFTPBrowserModel(host: nil, startDirectory: nil)
        let owner = SFTPListingTable.Coordinator(model)
        let table = NSTableView()
        let column = NSTableColumn(identifier: .init("name"))
        for name in ["report.pdf", "Test.swift", "test.json", "photo.png", "clip.mov", "link"] {
            owner.rows = [.init(name: name, kind: name == "link" ? .symlink : .file,
                                size: nil, modified: nil, permissions: nil)]
            let cell = try #require(owner.tableView(table, viewFor: column, row: 0) as? NSTableCellView)
            let image = try #require(cell.imageView?.image)
            #expect(image.isValid && image.size.width > 0)
        }
        #expect(model.transfers.isEmpty)
    }

    @Test func interruptSplitAndFinishExactlyOnce() async {
        let node = NSSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 420))
        node.isVertical = true
        node.addArrangedSubview(NSView(frame: node.bounds))
        node.addArrangedSubview(NSView(frame: node.bounds))
        node.adjustSubviews()
        let transition = SplitTransition()
        var completed = [Int]()
        transition.start(node: node, from: 0, to: 380) { completed.append(1) }
        transition.start(node: node, from: 380, to: 230) { completed.append(2) }
        await waitUntil("split settled") { !transition.isRunning }
        transition.finish()
        #expect(completed == [1, 2])
        #expect(abs(node.arrangedSubviews[0].frame.width - 230) < 2)
    }
}

extension WorkspaceDirectoryTests {
    @Test func paneDropCancelsOrSwapsWithoutLosingFocus() throws {
        let left = WorkspacePane(isFocused: true, start: .localDirectory("/tmp"))
        let right = WorkspacePane(isFocused: false, start: .localDirectory("/tmp"))
        let layout = WorkspaceLayout.split(vertical: true, position: 0.5, first: .pane(left), second: .pane(right))
        let item = Workspace(name: "Split", size: .init(width: 930, height: 550),
                             tabs: [WorkspaceTab(layout: layout)], selectedTabIndex: 0)
        let controller = try open(item, registry([item]))
        defer { finish(controller) }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let split = try #require(controller.selectedTab?.split)
        let source = try #require(split.panesInLayoutOrder.first)
        let target = try #require(split.panesInLayoutOrder.last)
        try #require(source !== target)
        let bounds = target.view.bounds
        let center = target.view.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        for cancel in [true, false] {
            let session = try #require(PaneDragSession(pane: source, controller: controller))
            session.begin()
            session.update(atWindowPoint: center)
            try #require(session.over == .pane(.center(ObjectIdentifier(target))))
            if cancel {
                session.cancel()
                #expect(split.panesInLayoutOrder.first === source)
            } else {
                session.finish()
                #expect(split.panesInLayoutOrder.last === source)
            }
            #expect(split.focusedPane === source)
        }
    }

    @Test func repeatedUndoQueuesRenamesInOrder() async throws {
        let registry = try registry()
        defer { try? FileManager.default.removeItem(at: folder) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        for name in ["Lab", "Notebook", "Journal"] {
            let prior = try #require(registry.snapshot[first.id])
            try await registry.apply(.rename(first.id, name), reviewing: registry.snapshot)
            undo.beginUndoGrouping()
            WorkspaceManagement.registerRename(restoring: prior, expected: name, in: undo, using: registry) {
                Issue.record("Unexpected rename failure: \($0)")
            }
            undo.endUndoGrouping()
        }
        #expect(!undo.undoActionName.isEmpty)
        for _ in 0..<3 { undo.undo() }
        await waitUntil("all restored") { registry.snapshot[first.id]?.name == first.name }
        for _ in 0..<3 { undo.redo() }
        await waitUntil("all reapplied") { registry.snapshot[first.id]?.name == "Journal" }
    }

    @Test func renameUndoRedoSkipsANewerRevision() async throws {
        let registry = try registry()
        defer { try? FileManager.default.removeItem(at: folder) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        try await registry.apply(.rename(first.id, "Lab"), reviewing: registry.snapshot)
        undo.beginUndoGrouping()
        var failures: [String] = []
        WorkspaceManagement.registerRename(restoring: first, expected: "Lab",
                                           in: undo, using: registry) { failures.append($0) }
        undo.endUndoGrouping()
        undo.undo()
        await waitUntil("name restored") { registry.snapshot[first.id]?.name == first.name }
        #expect(undo.canRedo && !undo.canUndo && registry.autoSaveSuspensionCount == 0)
        #expect(store.load() == registry.snapshot)
        undo.redo()
        await waitUntil("name reapplied") { registry.snapshot[first.id]?.name == "Lab" }
        #expect(undo.canUndo && !undo.canRedo && failures.isEmpty)
        #expect(store.load() == registry.snapshot && registry.autoSaveSuspensionCount == 0)
        try await registry.apply(.rename(first.id, "Later"), reviewing: registry.snapshot)
        undo.undo()
        #expect(!undo.canRedo && !undo.canUndo)
        #expect(failures == [L10n.text("workspace.renameConflict")])
        #expect(registry.autoSaveSuspensionCount == 0)
        #expect(store.load()[first.id]?.name == "Later")
    }
}
