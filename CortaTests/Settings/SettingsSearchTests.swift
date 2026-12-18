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
import Synchronization
import Testing

@testable import Corta

@MainActor
@Suite(.serialized, .configurationSerialized)
struct SettingsSearchTests {
    // The unit host can be inactive. Keep key status local to this window
    // while letting AppKit do the real shared-editor hand-off.
    private final class FocusWindow: NSWindow {
        private var key = false
        override var isKeyWindow: Bool { key }

        func setKey(_ value: Bool) {
            key = value
            NotificationCenter.default.post(
                name: key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
        }
    }

    @Test func capsuleFollowsTheSearchEditorAndKeyWindowBeforeTyping() async throws {
        // Keep the second editor owner stable across SwiftUI updates. The
        // first editable field on the General page can change during layout.
        let sidebar = NSHostingView(rootView: SettingsSidebar(navigation: SettingsNavigation()))
        let detail = NSTextField(string: "")
        let controller = NSViewController()
        controller.view = NSStackView(views: [sidebar, detail])
        let window = FocusWindow(contentViewController: controller)
        defer { window.close() }
        window.setContentSize(NSSize(width: 480, height: 640))
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        try await settle()
        let field = try #require(views(root).compactMap { $0 as? SettingsSearchTextField }.first)
        #expect(field.focusRingType == .none)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor())
        #expect(window.firstResponder === editor)
        window.setKey(true)
        #expect(field.showsFocus)
        window.setKey(false)
        #expect(!field.showsFocus)
        window.setKey(true)
        #expect(field.showsFocus)

        try #require(window.makeFirstResponder(detail))
        try await settle()
        #expect(detail.currentEditor() === editor)
        #expect(window.firstResponder === editor)
        #expect(!field.showsFocus)
        window.setKey(false)
        window.setKey(true)
        #expect(!field.showsFocus)
        try #require(window.makeFirstResponder(field))
        try await settle()
        #expect(field.currentEditor() === editor)
        #expect(field.showsFocus)
        window.setKey(false)
    }

    @Test func compositionKeepsNavigationKeysUntilCommitThenAnnouncesResults() async throws {
        let navigation = SettingsNavigation()
        var announcements = [String]()
        let sidebar = SettingsSidebar(navigation: navigation, announce: { announcements.append($0) })
        let window = NSWindow(contentViewController: NSHostingController(rootView: sidebar))
        defer { window.close() }
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        try await settle()
        let field = try #require(views(root).compactMap { $0 as? SettingsSearchTextField }.first)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("ziti", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle()
        try #require(editor.hasMarkedText())
        for command in [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)),
                        #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
            #expect(field.delegate?.control?(field, textView: editor, doCommandBy: command) == false)
        }
        #expect(announcements.isEmpty)
        #expect(navigation.destination == .page(.general))
        editor.insertText("字体", replacementRange: editor.markedRange())
        try await settle()
        #expect(!editor.hasMarkedText())
        #expect(navigation.search == "字体")
        let results = SettingsSearch.results("字体")
        try #require(results.count >= 2)
        try await key("\u{f701}", 125, in: editor)
        try await key("\u{f701}", 125, in: editor)
        try await key("\u{f700}", 126, in: editor)
        #expect(announcements == [results[0].label, results[1].label, results[0].label])
        try await key("\r", 36, in: editor)
        #expect(navigation.destination == results[0])
        try await key("\u{1b}", 53, in: editor)
        #expect(navigation.search.isEmpty)
    }
}

extension SettingsSearchTests {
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

extension SettingsSearchTests {
    @Test func privacySearchUsesRealControls() async throws {
        let controller = SettingsWindowController()
        let window = try #require(controller.window)
        defer { window.close() }
        let original = controller.model.configuration.serialized()
        window.setContentSize(NSSize(width: 760, height: 520))
        let root = try #require(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        #expect(Setting.remoteCopies.keys.isEmpty && Setting.droppedCopies.keys.isEmpty)
        for (setting, terms) in [
            (Setting.copyOnSelectLocalOnly, ["copy-on-select-local-only", "自动复制仅限本机",
                                             "Keep automatic copies on this Mac only"]),
            (.remoteCopies, ["Remote edit copies", "远程编辑副本", "Clean up safe copies", "清理可安全删除的副本"]),
            (.droppedCopies, ["Dropped file copies", "拖放文件副本", "Clean Now…", "立即清理…"]),
        ] {
            for query in terms {
                #expect(SettingsSearch.results(query).first == .control(setting))
            }
            controller.navigation.open(.control(setting))
            try await settle()
            try await verifyReveal(root, name: setting.rawValue)
        }
        #expect(controller.model.configuration.serialized() == original)
        #expect(!controller.model.remoteCleaning && controller.model.remoteResult == nil)
    }

    /// Include switches in this test window's Tab loop regardless of the
    /// user's Keyboard Navigation preference. The controls handle the keys.
    private final class KeyboardWindow: NSWindow {
        weak var tabTarget: NSView?

        func send(_ text: String, _ code: UInt16, type: NSEvent.EventType = .keyDown, repeated: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
            sendEvent(event)
        }

        override func selectNextKeyView(_ sender: Any?) {
            if let tabTarget { makeFirstResponder(tabTarget) } else { super.selectNextKeyView(sender) }
        }

        override func selectKeyView(following view: NSView) {
            if let tabTarget { makeFirstResponder(tabTarget) } else { super.selectKeyView(following: view) }
        }
    }

    @Test func privacyKeyboard() async throws {
        let controller = SettingsWindowController()
        let model = controller.model
        let window = KeyboardWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                                    styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller.window?.contentViewController
        defer { window.close() }
        let original = model.copyOnSelectLocalOnly
        let warning = model.configuration.pasteWarning
        defer {
            model.set(\.copyOnSelectLocalOnly, original)
            model.set(\.pasteWarning, warning)
        }
        let root = try #require(window.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        try await settle()
        let field = try #require(views(root).compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "settings-search"
        })
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        try await type("copy-on-select-local-only", in: editor)
        try await key(" ", 49, in: editor)
        #expect(editor.string.hasSuffix(" "))
        try await key("\r", 36, in: editor)
        try #require(controller.navigation.destination == .control(.copyOnSelectLocalOnly))
        #expect(model.copyOnSelectLocalOnly == original)
        let switches = views(root).compactMap { $0 as? NSSwitch }
        let marker = try #require(views(root).compactMap { $0 as? SettingsHighlightView }.first)
        let frame = marker.convert(marker.bounds, to: nil)
        let control = try #require(switches.first { frame.intersects($0.convert($0.bounds, to: nil)) })
        window.tabTarget = control
        try window.send("\t", 48)
        try await settle()
        try #require(window.firstResponder === control)
        let changes = Mutex(0)
        let token = NotificationCenter.default.addObserver(
            forName: ConfigurationStore.didChange, object: nil, queue: .main
        ) { _ in changes.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }
        try window.send(" ", 49)
        try window.send(" ", 49, repeated: true)
        try window.send(" ", 49, type: .keyUp)
        try await settle()
        #expect(model.copyOnSelectLocalOnly != original)
        #expect(changes.withLock { $0 } == 1)
        try await verifySavedChange(model, original: original, control: control, root: root)
    }

    private func verifySavedChange(
        _ model: SettingsModel, original: Bool, control: NSSwitch, root: NSView
    ) async throws {
        let file = ConfigurationStore.shared.fileURL
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(Configuration.parse(saved).configuration.copyOnSelectLocalOnly != original)
        var external = Configuration.parse(saved).configuration
        external.copyOnSelectLocalOnly = original
        external.pasteWarning = .always
        try external.serialized().write(to: file, atomically: true, encoding: .utf8)
        await waitUntil("the open window reflects the external edit") {
            model.copyOnSelectLocalOnly == original && model.configuration.pasteWarning == .always
        }
        root.layoutSubtreeIfNeeded()
        #expect(control.state == (original ? .on : .off))
    }
}
