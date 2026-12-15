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

@MainActor
@Suite(.serialized, .configurationSerialized)
struct SettingsSearchTests {
    @Test func labelsAndKeysResolveToRows() {
        for query in ["paste-warning", " PASTE   warning ", "粘贴前警告", "Paste warning"] {
            #expect(SettingsSearch.results(query).first == .control(.pasteWarning))
        }
        for query in ["restore-ssh-destinations", "Restore SSH destinations", "恢复 SSH 目的地", "恢复SSH目的地"] {
            #expect(SettingsSearch.results(query).first == .control(.restoreSSHDestinations))
        }
        for query in ["bind.split-right", "Split Pane Right", "向右拆分窗格"] {
            #expect(SettingsSearch.results(query).first == .command(.splitRight))
            #expect(SettingsSearch.commands(matching: query) == [.splitRight])
        }
        #expect(SettingsSearch.results(" \n ") == SettingsView.Category.allCases.map(SettingsDestination.page))
        #expect(SettingsSearch.results("no-such-setting-9834421").isEmpty)
        #expect(SettingsSearch.results("bind.quick-terminal").isEmpty)
        #expect(SettingsSearch.results("quick-terminal-screen").isEmpty)
        #expect(SettingsSearch.results("Keyboard & Mouse").first == .page(.keyboardMouse))
        #expect(SettingsSearch.results("键盘与鼠标").first == .page(.keyboardMouse))
        #expect(SettingsSearch.results("update-auto-check", updates: false).isEmpty)
        #expect(SettingsSearch.results("suggest-applications-folder", updates: false).isEmpty)
        #expect(SettingsSearch.results(L10n.text("status.item.cpu")).contains(.metric(.cpu)))
        for query in ["paste", "font", "SSH", "tab", "粘贴"] {
            let results = SettingsSearch.results(query)
            #expect(!results.isEmpty)
            #expect(results.count == Set(results).count)
        }
    }

    @Test func registrationCoversScalarKeysAndCommands() {
        let keys = Configuration.scalarSections.flatMap { $0.keys.map(\.name) }
        #expect(Setting.allCases.flatMap(\.keys).sorted() == keys.sorted())
        for setting in Setting.allCases {
            for key in setting.keys {
                #expect(SettingsSearch.results(key, updates: true).first == .control(setting))
            }
        }
        for command in TerminalCommand.allCases {
            #expect(SettingsSearch.results("bind." + command.rawValue).first == .command(command))
        }
    }

    @Test func historyRestoresTargetsAndVisibleCommandFilters() {
        let navigation = SettingsNavigation()
        navigation.open(.control(.pasteWarning))
        let first = navigation.request
        navigation.open(.control(.pasteWarning))
        #expect(navigation.request > first)
        navigation.open(.control(.copyOnSelect))
        navigation.editSearch("向右拆分窗格")
        navigation.open(.command(.splitRight))
        #expect(navigation.shortcutSearch == TerminalCommand.splitRight.title)
        navigation.goBack()
        #expect(navigation.destination == .control(.copyOnSelect))
        #expect(navigation.shortcutSearch.isEmpty && navigation.search.isEmpty)
        navigation.goBack()
        #expect(navigation.destination == .control(.pasteWarning))
        navigation.goForward()
        navigation.goForward()
        #expect(navigation.shortcutSearch == TerminalCommand.splitRight.title)
        navigation.editSearch("paste-warning")
        navigation.open(.control(.pasteWarning))
        navigation.goBack()
        #expect(navigation.destination == .command(.splitRight))
        #expect(navigation.shortcutSearch == TerminalCommand.splitRight.title)
        navigation.editFilter("")
        #expect(navigation.destination == .page(.shortcuts))
        navigation.open(.command(.splitRight))
        navigation.editSearch("")
        #expect(navigation.shortcutSearch.isEmpty)
        navigation.editFilter("copy")
        navigation.go(to: .general)
        navigation.goBack()
        #expect(navigation.shortcutSearch.isEmpty)
    }

    @Test func historyRevealsOffscreenRows() async throws {
        let controller = SettingsWindowController()
        let window = try #require(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 760, height: 520))
        let root = try #require(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        let navigation = controller.navigation
        navigation.open(.control(.statusNetworkInterface))
        try await settle()
        try await verifyReveal(root, name: "interface")
        navigation.open(.control(.appearance))
        try await settle()
        try await verifyReveal(root, name: "appearance")
        navigation.goBack()
        try await settle()
        try await verifyReveal(root, name: "back")
        navigation.goForward()
        try await settle()
        try await verifyReveal(root, name: "forward")
        navigation.open(.metric(.cpu))
        try await settle()
        try await verifyReveal(root, name: "cpu")
    }

    @Test func keyboardRevealsControlsInNarrowWindow() async throws {
        let controller = SettingsWindowController()
        let window = try #require(controller.window)
        defer { window.close() }
        let navigation = controller.navigation
        let original = controller.model.configuration.serialized()
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 760, height: 520))
        let root = try #require(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        try await settle()
        let field = try #require(views(root).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "settings-search"
        })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        try await type("paste-warning", in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == .control(.pasteWarning))
        try await verifyReveal(root, name: "paste")
        try await key("\u{1b}", 53, in: editor)
        #expect(navigation.search.isEmpty)
        try await type("focus-follows-mouse", in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == .control(.focusFollowsMouse))
        try await verifyReveal(root, name: "mouse")
        #expect(window.firstResponder === editor)
        try await Task.sleep(for: .milliseconds(1650))
        #expect(!views(root).contains { $0 is SettingsHighlightView })
        try await key("\r", 36, in: editor)
        try await verifyReveal(root, name: "repeat")
        window.appearance = NSAppearance(named: .darkAqua)
        try await key("\u{1b}", 53, in: editor)
        try await type("restore-ssh-destinations", in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == .control(.restoreSSHDestinations))
        try await verifyReveal(root, name: "restore")
        try await checkCommand(editor, navigation, root)
        #expect(controller.model.configuration.serialized() == original)
    }

    private func checkCommand(_ editor: NSTextView, _ navigation: SettingsNavigation, _ root: NSView) async throws {
        try await key("\u{1b}", 53, in: editor)
        try await type("bind.split-", in: editor)
        let results = SettingsSearch.results("bind.split-")
        try #require(results.count >= 2)
        try await key("\u{f701}", 125, in: editor)
        try await key("\u{f701}", 125, in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == results[1])
        try await key("\u{f700}", 126, in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == .command(.splitRight))
        #expect(navigation.shortcutSearch == TerminalCommand.splitRight.title)
        try await verifyReveal(root, name: "command")
        try await key("\u{1b}", 53, in: editor)
        #expect(navigation.shortcutSearch.isEmpty)
        try await type("no-such-setting-9834421", in: editor)
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == .page(.shortcuts))
    }

    private func views(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views($0) }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }

    private func type(_ text: String, in editor: NSTextView) async throws {
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await settle()
    }

    private func key(_ text: String, _ code: UInt16, in editor: NSTextView) async throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: code >= 125 ? [.function, .numericPad] : [],
            timestamp: 0, windowNumber: editor.window?.windowNumber ?? 0, context: nil, characters: text,
            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        editor.keyDown(with: event)
        try await settle()
    }

    private func verifyReveal(_ root: NSView, name: String) async throws {
        // Layout and scrolling can take different numbers of turns during font discovery.
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            root.layoutSubtreeIfNeeded()
            if let view = views(root).compactMap({ $0 as? SettingsHighlightView }).first,
                let window = view.window, !view.bounds.isEmpty,
                window.contentLayoutRect.contains(view.convert(view.bounds, to: nil))
            {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(150))
        root.layoutSubtreeIfNeeded()
        if let path = ProcessInfo.processInfo.environment["CORTA_SEARCH_EVIDENCE"] {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: url.appendingPathComponent(name + ".png"))
        }
        let marker = try #require(views(root).compactMap { $0 as? SettingsHighlightView }.first)
        let window = try #require(marker.window)
        let frame = marker.convert(marker.bounds, to: nil)
        #expect(window.contentLayoutRect.contains(frame))
        #expect(marker.bounds.height > 0)
        #expect(marker.visibleRect.height >= marker.bounds.height - 1)
    }
}
