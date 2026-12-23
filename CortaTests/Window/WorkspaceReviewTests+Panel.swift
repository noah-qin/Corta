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

extension WorkspaceReviewTests {
    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func keyboardReviewCanReachAndConfirmAnAddedPane() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let saved = try await save(source)
        let local = try #require(source.tabs.first?.split.panesInLayoutOrder.first)
        _ = local.session?.write(Array("cd build\n".utf8))
        await waitUntil("a changed local folder") { local.workspaceProposal.directory == folder("build") }
        let debug = source.addTab(setup: .init(workingDirectory: folder("build")))
        debug.customTitle = "Debug"
        let panel = try #require(coordinator.review(source, mode: .update))
        defer { if panel.sheetParent != nil { panel.dismissReview() } }
        await waitUntil("checked starting directories") { !panel.review.isChecking }
        let rows = panel.review.rows.filter { !$0.unchanged }
        try #require(rows.count == 2 && panel.review.remaining == 1)
        let root = try #require(panel.contentView)
        root.layoutSubtreeIfNeeded()
        let actions = try await expandedStartMenus(in: root, panel: panel, rows: rows)
        let pending = rows.first { $0.needsConfirmation }
        let addedRow = try #require(pending)
        let addedMenu = actions.first {
            $0.cell?.accessibilityLabel()?.contains(addedRow.place.label) == true
        }
        let added = try #require(addedMenu)
        try tab(to: added, in: panel)
        let other = try #require(actions.first { $0 !== added })
        try tab(to: other, in: panel)
        try tab(to: added, in: panel, backwards: true)
        #expect(!panel.review.canSave)
        let menu = try #require(added.menu)
        #expect(menu.indexOfItem(withTitle: L10n.text("workspace.keep")) == -1)
        let current = menu.indexOfItem(withTitle: L10n.text("workspace.useCurrent"))
        try #require(current >= 0)
        menu.performActionForItem(at: current)
        #expect(panel.review.canSave)
        #expect(panel.review.rows.last?.choice == .localDirectory(folder("build")))
        #expect(panel.review.rows.first?.choice == saved.panes.first?.start)
        #expect(store.load()[saved.id] == saved)
        await waitUntil("review reflected the confirmation") { added.menu !== menu }
        let home = menu.indexOfItem(withTitle: L10n.text("workspace.home"))
        try #require(home >= 0)
        menu.performActionForItem(at: home)
        #expect(panel.review.rows.last?.choice == .localDirectory(folder("build")))
        panel.dismissReview()
        await waitUntil("cancelled the proposed update") { source.window?.attachedSheet == nil }
        #expect(store.load()[saved.id] == saved)
    }

    private func expandedStartMenus(
        in root: NSView, panel: WorkspaceReviewPanel, rows: [WorkspaceReview.Row]
    ) async throws -> [NSPopUpButton] {
        let visible = startMenus(in: root)
        try #require(visible.count == rows.count)
        #expect(rows.allSatisfy { row in
            visible.contains { $0.cell?.accessibilityLabel()?.contains(row.place.label) == true }
        })
        panel.review.showingLayout = true
        await waitUntil("expanded saved starts") { self.startMenus(in: root).count == panel.review.rows.count }
        let menus = self.startMenus(in: root)
        let actions = rows.compactMap { row in
            menus.first { $0.cell?.accessibilityLabel()?.contains(row.place.label) == true }
        }
        try #require(actions.count == rows.count)
        for (row, action) in zip(rows, actions) {
            let cell = try #require(action.cell)
            #expect(cell.accessibilityIdentifier() == "workspace.chooseStart")
            #expect(cell.accessibilityLabel()?.contains(row.place.label) == true)
        }
        return actions
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement),
          arguments: [UInt16(36), UInt16(76)])
    func savingFromAStartMenuKeepsHeldReturnOutOfTheTerminal(_ code: UInt16) async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let window = try #require(source.window)
        let terminal = try #require(source.selectedTab?.split.focusedPane?.terminalView)
        let manager = WorkspaceCoordinator(store: store)
        manager.finishStartup()
        let panel = try #require(manager.review(source, mode: .save))
        defer { if panel.sheetParent != nil { panel.dismissReview() } }
        await waitUntil("ready to tab from the name") {
            panel.nameField?.currentEditor() != nil && panel.review.canSave
        }
        let root = try #require(panel.contentView)
        let first = try #require(startMenus(in: root).first)
        await waitUntil("menu enabled after the directory check") { first.canBecomeKeyView }
        try tab(to: first, in: panel)
        try #require(panel.firstResponder === first)
        let text = code == 36 ? "\r" : "\u{3}"
        func press(_ target: NSWindow, repeatKey: Bool = false, type: NSEvent.EventType = .keyDown) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: target.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: code))
        }
        let up = try press(window, type: .keyUp)
        defer { NSApp.sendEvent(up) }
        try #require(panel.performKeyEquivalent(with: press(panel)))
        await waitUntil("saved and returned to the running session") {
            window.attachedSheet == nil && source.workspaceID != nil && window.firstResponder === terminal
        }
        // NSApp routes synthetic key events to the current key window.
        window.makeKeyAndOrderFront(nil)
        var bytes: [UInt8] = []
        terminal.onKeyBytes = { bytes += $0 }
        for _ in 0..<3 { NSApp.sendEvent(try press(window, repeatKey: true)) }
        NSApp.sendEvent(up)
        #expect(bytes.isEmpty)
        NSApp.sendEvent(try press(window))
        #expect(bytes == [13])
    }

    private func startMenus(in view: NSView) -> [NSPopUpButton] {
        if let menu = view as? NSPopUpButton { return [menu] }
        return view.subviews.flatMap { startMenus(in: $0) }
    }

    private func tab(to target: NSView, in panel: NSPanel, backwards: Bool = false) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: backwards ? [.shift] : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: backwards ? "\u{19}" : "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        // Full keyboard access can include the sheet's other controls.
        for _ in 0..<14 {
            panel.sendEvent(event)
            if panel.firstResponder === target { return }
        }
        Issue.record("Tab did not reach the expected start menu")
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func attachedSheetBlocksMarkedReturnThenSavesAndRestoresTheResponder() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let manager = WorkspaceCoordinator(store: store)
        manager.finishStartup()
        let window = try #require(source.window)
        let tab = try #require(source.selectedTab)
        let previous = window.firstResponder
        let session = tab.split.focusedPane?.session
        let panel = try #require(manager.review(source, mode: .save))
        defer { if panel.sheetParent != nil { panel.dismissReview() } }
        #expect(window.attachedSheet === panel && manager.review(source, mode: .save) == nil)
        await waitUntil("selected workspace name") { panel.nameField?.currentEditor() != nil && panel.review.canSave }
        let editor = try #require(panel.nameField?.currentEditor() as? NSTextView)
        #expect(editor.selectedRange().length == panel.review.name.utf16.count)
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        editor.setMarkedText("kaifa", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: editor.selectedRange())
        #expect(editor.hasMarkedText() && !panel.performKeyEquivalent(with: enter))
        #expect(store.load().records.isEmpty && source.workspaceID == nil)
        editor.insertText("开发", replacementRange: editor.markedRange())
        #expect(!editor.hasMarkedText() && panel.review.name == "开发")
        #expect(panel.performKeyEquivalent(with: enter))
        await waitUntil("review saved once") { window.attachedSheet == nil && source.workspaceID != nil }
        #expect(store.load().records.map(\.name) == ["开发"])
        #expect(source.selectedTab === tab && session === tab.split.focusedPane?.session)
        await waitUntil("keyboard returned to the source") { window.firstResponder === previous }
        let cancel = try #require(manager.review(source, mode: .saveAs))
        await waitUntil("Save As sheet") { cancel.review.canSave }
        cancel.review.name = "Cancelled"
        let before = store.load()
        cancel.dismissReview()
        await waitUntil("cancel ended the sheet") { window.attachedSheet == nil }
        #expect(store.load() == before && source.workspaceID == before.records.first?.id)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func sourceChangesAtTheWriteBoundaryAndCannotRebind() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let form = try await review(source, .save)
        let reorder: @MainActor @Sendable () -> Void = { source.moveTab(from: 0, to: 1) }
        var concurrent = store
        concurrent.prepare = { _ in
            DispatchQueue.main.sync { reorder() }
            return 0
        }
        await #expect(throws: WorkspaceStore.Failure.stale) { try await form.commit(to: concurrent) }
        #expect(store.load().records.isEmpty && source.workspaceID == nil)
        #expect(source.tabs.allSatisfy { $0.workspaceTabID == nil })
    }
}
