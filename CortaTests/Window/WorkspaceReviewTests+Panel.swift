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
        let held = SuspendingClock.now
        try #require(panel.performKeyEquivalent(with: press(panel)))
        await waitUntil("saved and returned to the running session") {
            window.attachedSheet == nil && source.workspaceID != nil && window.firstResponder === terminal
        }
        // Model holding Return beyond the old two-second expiry even
        // on machines where the workspace finishes saving immediately.
        if code == 36 {
            try await Task.sleep(until: held + .milliseconds(2_100), clock: .suspending)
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

        // If another app received the key-up, the next fresh press must
        // still work. Only repeats of the original press are suppressed.
        WorkspaceKeys.consumeUntilRelease(try press(window))
        NSApp.sendEvent(try press(window, repeatKey: true))
        #expect(bytes == [13])
        NSApp.sendEvent(try press(window))
        #expect(bytes == [13, 13])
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
