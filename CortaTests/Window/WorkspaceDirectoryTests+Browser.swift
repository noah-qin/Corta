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
import SwiftUI
import Testing

@testable import Corta

extension WorkspaceDirectoryTests {
    private func key(_ code: UInt16, text: String, in window: NSWindow, repeated: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
    }

    @Test func zeroWindowsAndNoRecordsHideReviewAndNeverPickAClosedWindow() throws {
        let manager = try registry([])
        defer { finish() }
        let browser = WorkspaceBrowser(coordinator: manager, host: nil)
        defer { browser.dismiss() }
        #expect(browser.canBecomeKey)
        #expect(!browser.styleMask.contains(.titled))
        #expect(browser.standardWindowButton(.closeButton) == nil)
        #expect(browser.selection.all.isEmpty && browser.selection.footer == nil)
        manager.install(try store.replace([first], reviewing: manager.snapshot))
        browser.refresh()
        #expect(browser.selection.rows.count == 1 && browser.selection.current == nil)
        #expect(browser.selection.footer == nil)
        manager.present = { _, _ in Issue.record("empty-query Return opened a closed workspace") }
        browser.perform(.review)
    }

    @Test func compositionOwnsArrowsEscapeAndReturnAndARepeatedReturnCannotReopen() async throws {
        let manager = try registry()
        let host = open(first, manager, ordinary: true)
        let dev = open(first, manager)
        defer { finish(dev, host) }
        var opened: [UUID] = []
        manager.present = { record, _ in opened.append(record.id) }
        host.showWindow(nil)
        let browser = WorkspaceBrowser(coordinator: manager, host: host.window)
        browser.present()
        defer { browser.dismiss() }
        await waitUntil("workspace search field editor") { browser.search?.currentEditor() != nil }
        let editor = try #require(browser.search?.currentEditor() as? NSTextView)
        let field = try #require(browser.search)
        #expect(field.focusRingType == .none)
        #expect(field.superview is WorkspaceFieldContainer)
        let enter = try key(36, text: "\r", in: browser)
        let down = try key(125, text: "\u{f701}", in: browser)
        let escape = try key(53, text: "\u{1b}", in: browser)
        editor.setMarkedText("kaifa", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: editor.selectedRange())
        #expect(editor.hasMarkedText() && browser.composing)
        for event in [enter, down, escape] { #expect(!browser.performKeyEquivalent(with: event)) }
        editor.insertText("Dev", replacementRange: editor.markedRange())
        #expect(browser.selection.current?.record == first)
        #expect(browser.performKeyEquivalent(with: escape))
        #expect(browser.selection.query.isEmpty && browser.isVisible)
        let live = try #require(browser.selection.current)
        manager.detach(dev)
        #expect(browser.selection.current?.action == .open)
        browser.perform(.select(live))
        #expect(browser.isVisible && opened.isEmpty)
        #expect(browser.performKeyEquivalent(with: try key(36, text: "\r", in: browser, repeated: true)))
        #expect(opened.isEmpty)
        #expect(browser.performKeyEquivalent(with: enter))
        #expect(!browser.isVisible && opened == [first.id])
    }

    @Test func searchIsReadyOnlyAfterJoiningThePanel() throws {
        let manager = try registry()
        defer { finish() }
        let selection = WorkspaceSelection()
        selection.reset(manager.items(from: nil))
        var fields = [NSSearchField]()
        let list = WorkspaceBrowserView(
            selection: selection, fieldReady: { field in
                #expect(field.window != nil)
                fields.append(field)
            }, act: { _ in })
        let host = NSHostingView(rootView: list)
        host.setFrameSize(NSSize(width: 540, height: 460))
        host.layoutSubtreeIfNeeded()
        #expect(fields.isEmpty)
        let panel = NSPanel(contentRect: host.bounds, styleMask: .titled, backing: .buffered, defer: false)
        defer { panel.close() }
        panel.contentView = host
        panel.layoutIfNeeded()
        try #require(fields.last?.window === panel)
    }

    @Test func returningFromDetailsKeepsTheFilterAndRoutesArrowsToTheList() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        defer { finish(dev) }
        // Exercise the real field editor offscreen. A nonactivating panel
        // ordered front can pick up typing or close when another app wins
        // focus during the trip through the details view.
        let browser = WorkspaceBrowser(coordinator: manager, host: dev.window)
        defer { browser.dismiss(restore: false) }
        func ready() -> Bool {
            browser.contentView?.layoutSubtreeIfNeeded()
            return browser.search?.currentEditor() != nil
        }
        await waitUntil("initial search editor") { ready() }
        let editor = try #require(browser.search?.currentEditor() as? NSTextView)
        editor.insertText("S", replacementRange: editor.selectedRange())
        try #require(browser.selection.rows.map(\.id) == [second.id, third.id])
        let escape = try key(53, text: "\u{1b}", in: browser)
        let down = try key(125, text: "\u{f701}", in: browser)
        for id in [second.id, third.id] {
            let row = try #require(browser.selection.current)
            #expect(row.id == id)
            let old = try #require(browser.search)
            browser.perform(.inspect(row))
            await waitUntil("list replaced by details") {
                browser.contentView?.layoutSubtreeIfNeeded()
                return old.window == nil
            }
            #expect(browser.performKeyEquivalent(with: escape))
            await waitUntil("search editor restored") { ready() }
            let field = try #require(browser.search)
            #expect(field.window === browser && field.stringValue == "S")
            #expect(browser.firstResponder === field.currentEditor())
            #expect(browser.performKeyEquivalent(with: down))
        }
        #expect(browser.selection.current?.id == second.id)
    }

    @Test func offlineHintsFollowOnlyClosedRowsAndRecheckWhenAnOwnerCloses() async throws {
        let offline = Self.workspace("Archive", paths: [folder.appendingPathComponent("offline").path])
        let manager = try registry([offline])
        let live = open(offline, manager)
        defer { finish(live) }
        let browser = WorkspaceBrowser(coordinator: manager, host: nil)
        defer { browser.dismiss() }
        #expect(browser.selection.unavailable.isEmpty)
        manager.detach(live)
        browser.refresh()
        await waitUntil("offline hint") { browser.selection.unavailable.contains(offline.id) }
        #expect(manager.bind(offline.id, to: live))
        browser.refresh()
        #expect(browser.selection.unavailable.isEmpty)
    }

    @Test func reviewActionUsesTheOpenerAfterHighlightMovesAndHidesForBoundWorkspace() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        let search = open(second, manager)
        let ordinary = open(third, manager, ordinary: true)
        defer { finish(dev, search, ordinary) }
        let devWindow = try #require(dev.window)
        dev.showWindow(nil)
        let devBrowser = WorkspaceBrowser(coordinator: manager, host: devWindow)
        devBrowser.present()
        #expect(devBrowser.selection.footer == nil)
        devBrowser.perform(.review)
        #expect(devWindow.attachedSheet == nil)
        devBrowser.dismiss()

        let ordinaryWindow = try #require(ordinary.window)
        ordinary.showWindow(nil)
        let browser = WorkspaceBrowser(coordinator: manager, host: ordinaryWindow)
        browser.present()
        browser.selection.move(1)
        browser.selection.highlight(second.id)
        #expect(browser.selection.current?.id == second.id)
        browser.perform(.review)
        let sheet = try #require(ordinaryWindow.attachedSheet as? WorkspaceReviewPanel)
        #expect(sheet.review.source === ordinary)
        #expect(sheet.review.mode == .save)
        #expect(search.window?.attachedSheet == nil)
        sheet.dismissReview()
        await waitUntil("sheet dismissed") { ordinaryWindow.attachedSheet == nil }
    }

    @Test func outsideClickClosesTheSwitcherAndNewWorkspaceCreatesRecord() async throws {
        let manager = try registry()
        let dev = open(first, manager)
        defer { finish(dev) }
        let window = try #require(dev.window)
        dev.showWindow(nil)
        let before = window.firstResponder
        let browser = WorkspaceBrowser(coordinator: manager, host: window)
        browser.present()
        #expect(!browser.consumeOutsideClick(in: browser))
        #expect(browser.consumeOutsideClick(in: window))
        #expect(!browser.isVisible && window.firstResponder === before)

        let dir = folder.appendingPathComponent("NewProject", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let creation = WorkspaceCreationModel(coordinator: manager)
        creation.pickFolder(dir.path)
        await creation.checkTask?.value
        #expect(creation.name == "NewProject")
        #expect(creation.folderAvailable && creation.canCreate)
        creation.editName("Dev")
        #expect(creation.nameProblem == L10n.text("workspace.duplicateName"))
        #expect(!creation.canCreate)
        creation.editName("a\nb")
        #expect(creation.nameProblem == L10n.text("workspace.invalidName"))
        #expect(!creation.canCreate)
        creation.editName("Fresh Space")
        #expect(creation.nameProblem == nil && creation.canCreate)
        let created = try await creation.commit()
        #expect(created.name == "Fresh Space")
        #expect(manager.snapshot[created.id]?.panes.first?.start == .localDirectory(dir.path))
        #expect(store.load()[created.id] == created)
    }

    @Test func browserCommandNTriggersCreateEvenWhenEmpty() throws {
        let manager = try registry([])
        defer { finish() }
        let browser = WorkspaceBrowser(coordinator: manager, host: nil)
        defer { browser.dismiss(restore: false) }
        let cmdN = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: browser.windowNumber, context: nil, characters: "n",
            charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45))
        #expect(browser.performKeyEquivalent(with: cmdN))
        #expect(!browser.isVisible)
        (NSApp.delegate as? AppDelegate)?.workspaceCreationPanel?.dismiss()
    }
}
