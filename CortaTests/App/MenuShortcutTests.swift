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

/// Menu key equivalents match in menu order: the first item claiming a
/// keystroke wins and every later item is a dead key. The stock storyboard's
/// Format ▸ Font ▸ Smaller claimed ⌘- ahead of View ▸ Smaller and sent it to
/// the font panel's `modifyFont:`, which a terminal does not implement — so
/// ⌘- did nothing (Track D's View menu item was correct all along). The
/// rich-text Format menu was removed wholesale; these tests pin the
/// invariant behind that decision.
@MainActor
@Suite(.serialized, .configurationSerialized)
struct MenuShortcutTests {
    /// Every menu item with a key equivalent, as (item, "Menu > Item" path).
    private static func shortcuts(
        in menu: NSMenu, path: String = ""
    ) -> [(item: NSMenuItem, path: String)] {
        var result: [(NSMenuItem, String)] = []
        for item in menu.items {
            let title = path.isEmpty ? item.title : "\(path) > \(item.title)"
            if !item.keyEquivalent.isEmpty {
                result.append((item, title))
            }
            if let submenu = item.submenu {
                result.append(contentsOf: shortcuts(in: submenu, path: title))
            }
        }
        return result
    }

    /// A normalized keystroke: lowercase key plus effective modifiers (an
    /// uppercase keyEquivalent implies ⇧).
    private static func keystroke(of item: NSMenuItem) -> String {
        var mask = item.keyEquivalentModifierMask
        if item.keyEquivalent != item.keyEquivalent.lowercased() {
            mask.insert(.shift)
        }
        let relevant = mask.intersection([.command, .option, .control, .shift])
        return "\(item.keyEquivalent.lowercased()) \(relevant.rawValue)"
    }

    @Test func noKeystrokeIsClaimedByTwoMenuItems() throws {
        let menu = try #require(NSApp.mainMenu)
        // As a menu opens: AppKit's injected Edit items are pruned then, and a
        // runner with no interactive session injects Emoji & Symbols twice.
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        for item in menu.items { if let submenu = item.submenu { delegate.menuNeedsUpdate(submenu) } }
        var seen: [String: String] = [:]
        var duplicates: [String] = []
        for (item, path) in Self.shortcuts(in: menu) {
            let key = Self.keystroke(of: item)
            if let existing = seen[key] {
                duplicates.append("\(existing) vs \(path)")
            } else {
                seen[key] = path
            }
        }
        #expect(duplicates.isEmpty, "duplicate key equivalents: \(duplicates.joined(separator: ", "))")
    }

    /// One source of truth. The menu bar, the command palette and
    /// Help ▸ Keyboard Shortcuts must all show the key that actually runs the
    /// command; the palette and the sheet both read
    /// `keybindings[command]?.displayText`, and this pins the third consumer,
    /// the one AppKit dispatches from. A menu item whose key equivalent
    /// drifted from the table is a shortcut the sheet documents and the app
    /// does not have.
    @Test func everyMenuKeyEquivalentComesFromTheBindings() throws {
        let menu = try #require(NSApp.mainMenu)
        let bindings = ConfigurationStore.shared.configuration.keybindings
        for command in TerminalCommand.allCases {
            let shortcut = bindings[command]
            for (item, path) in Self.items(for: command, in: menu) {
                #expect(
                    item.keyEquivalent == (shortcut?.menuKeyEquivalent ?? ""),
                    "\(path): key equivalent does not match bind.\(command.rawValue)")
                #expect(
                    item.keyEquivalentModifierMask == (shortcut?.menuModifierMask ?? []),
                    "\(path): modifier mask does not match bind.\(command.rawValue)")
            }
        }
    }

    /// A command with no binding must be keyless everywhere: no menu key
    /// equivalent, and an em dash in the sheet rather than a stale glyph.
    /// `equalize-panes` ships unbound, so the invariant has a live case.
    @Test func anUnboundCommandIsKeylessEverywhere() throws {
        let menu = try #require(NSApp.mainMenu)
        let bindings = ConfigurationStore.shared.configuration.keybindings
        let unbound = TerminalCommand.allCases.filter { bindings[$0] == nil }
        #expect(unbound.contains(.equalizePanes))
        for command in unbound {
            for (item, path) in Self.items(for: command, in: menu) {
                #expect(item.keyEquivalent.isEmpty, "\(path) still carries a key equivalent")
            }
            #expect(bindings[command]?.displayText == nil)
        }
    }

    /// Nothing rejects two `bind.` lines naming one keystroke, so the
    /// resolution has to be defined rather than arbitrary: the first command
    /// in `TerminalCommand.allCases` order wins where Corta decides, and the
    /// sheet prints the key twice, which is how the user sees the collision.
    @Test func collidingBindingsResolveInADeclarationOrder() throws {
        let (configuration, unknown) = Configuration.parse("bind.split-down = cmd+d")
        #expect(unknown.isEmpty)
        let bindings = configuration.keybindings
        let commandD = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "d", charactersIgnoringModifiers: "d",
            isARepeat: false, keyCode: 2)!
        #expect(bindings.commands(boundTo: commandD) == [.splitRight, .splitDown])
    }

    /// Every menu item sending `command`'s action, with its menu path. Items
    /// distinguished only by tag (the five Find items) are filtered the same
    /// way `AppDelegate.applyKeybindings` filters them.
    private static func items(
        for command: TerminalCommand, in menu: NSMenu, path: String = ""
    ) -> [(item: NSMenuItem, path: String)] {
        var result: [(NSMenuItem, String)] = []
        for item in menu.items {
            let title = path.isEmpty ? item.title : "\(path) > \(item.title)"
            if item.action == command.action, command.menuTag.map({ $0 == item.tag }) ?? true {
                result.append((item, title))
            }
            if let submenu = item.submenu {
                result.append(contentsOf: items(for: command, in: submenu, path: title))
            }
        }
        return result
    }

    @Test("context menu shortcuts follow current bindings, including rebinds and unbinding")
    func contextMenuUsesCurrentBindings() throws {
        let original = ConfigurationStore.shared.configuration
        let split = SplitViewController()
        _ = split.view
        defer { split.teardown() }
        let pane = try #require(split.focusedPane)
        let commands: [TerminalCommand] = [
            .copy, .paste, .selectAll, .find, .newTab, .splitRight, .splitDown, .renameTab, .close,
        ]
        let rebound = Configuration.parse("bind.split-right = cmd+e\nbind.copy =").0
        #expect(rebound.keybindings[.copy] == nil)
        #expect(rebound.keybindings[.splitRight] == Shortcut.parse("cmd+e"))
        // Hosted CI has no Metal 4 device, so the pane may show a fallback
        // instead of installing terminalView. Menu construction needs no GPU.
        _ = TerminalView(frame: .zero)
        for config in [original, rebound] {
            let menu = pane.commands.contextMenu(bindings: config.keybindings)
            for command in commands {
                let item = try #require(menu.items.first { $0.action == command.action })
                #expect(item.tag == (command.menuTag ?? 0))
                #expect(item.keyEquivalent == (config.keybindings[command]?.menuKeyEquivalent ?? ""))
                #expect(item.keyEquivalentModifierMask == (config.keybindings[command]?.menuModifierMask ?? []))
            }
        }
    }

    @Test func closeWindowIsDistinctFromClosingTheFocusedPane() throws {
        let menu = try #require(NSApp.mainMenu)
        let items = Self.items(for: .closeWindow, in: menu)
        #expect(items.count == 1)
        let item = try #require(items.first?.0)
        #expect(item.target == nil)
        #expect(item.action == #selector(TerminalWindowController.closeTerminalWindow(_:)))
        #expect(item.action != TerminalCommand.close.action)
        #expect(item.keyEquivalent == "W")
        #expect(item.keyEquivalentModifierMask == .command)
        let (custom, unknown) = Configuration.parse("sequence.split-right = shift+cmd+w > r")
        #expect(unknown.isEmpty)
        #expect(custom.keybindings[.closeWindow] == nil)
        #expect(custom.keybindings[.close] == Shortcut.parse("cmd+w"))
        let (off, unparsed) = Configuration.parse("bind.close-window = ")
        #expect(unparsed.isEmpty)
        #expect(off.keybindings[.closeWindow] == nil)
    }

    @Test func commandMinusIsTheViewMenusSmaller() throws {
        let menu = try #require(NSApp.mainMenu)
        let claims = Self.shortcuts(in: menu).filter {
            $0.item.keyEquivalent == "-" && $0.item.keyEquivalentModifierMask == .command
        }
        #expect(claims.count == 1)
        #expect(claims.first?.path == "View > Smaller")
        #expect(claims.first?.item.action == #selector(PaneCommands.decreaseFontSize(_:)))
    }
}

@MainActor
extension MenuShortcutTests {
    private static func keyEvent(for shortcut: Shortcut, keyCode: UInt16 = 0) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: shortcut.modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: shortcut.key,
            charactersIgnoringModifiers: shortcut.key, isARepeat: false, keyCode: keyCode))
    }

    @Test("every command in every category searches, rebinds, clears, and resets cleanly",
          arguments: CommandCategory.allCases)
    func shortcutLifecycleAcrossAllCommands(_ category: CommandCategory) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        let temp = Shortcut("j", [.control, .option, .shift, .command])
        let tempEvent = try Self.keyEvent(for: temp)
        let commands = TerminalCommand.allCases.filter { $0.category == category }
        #expect(!commands.isEmpty)

        for command in commands {
            let defaultShortcut = command.defaultShortcut
            #expect(SettingsSearch.commands(matching: command.title).contains(command), "\(command.rawValue)")

            model.setShortcut(temp, for: command)
            await model.waitForPendingEdits()
            let rebound = ConfigurationStore(fileURL: file, retryDelay: 60).configuration.keybindings
            #expect(rebound[command] == temp, "\(command.rawValue) rebind")
            #expect(rebound.commands(boundTo: tempEvent) == [command], "\(command.rawValue) unique target")
            if let defaultShortcut, defaultShortcut != temp {
                let defaultEvent = try Self.keyEvent(for: defaultShortcut)
                #expect(!rebound.commands(boundTo: defaultEvent).contains(command), "\(command.rawValue) old key")
            }

            model.setShortcut(nil, for: command)
            await model.waitForPendingEdits()
            let cleared = ConfigurationStore(fileURL: file, retryDelay: 60).configuration.keybindings
            #expect(cleared[command] == nil, "\(command.rawValue) clear")
            #expect(cleared.hasOverride(command), "\(command.rawValue) keeps explicit unbind")
            #expect(cleared.displayText(for: command) == nil, "\(command.rawValue) keyless display")

            model.resetShortcut(command)
            await model.waitForPendingEdits()
            let restored = ConfigurationStore(fileURL: file, retryDelay: 60).configuration.keybindings
            #expect(restored[command] == defaultShortcut, "\(command.rawValue) reset")
            #expect(!restored.hasOverride(command), "\(command.rawValue) removes override")
        }
    }

    @Test("rebind rejects fixed menu, occupied, sequence prefix, and recall hotkey conflicts",
          arguments: [
              "cmd+q", "cmd+h", "alt+cmd+h", "cmd+m", "cmd+/", "ctrl+cmd+f",
              "cmd+z", "shift+cmd+z", "cmd+x", "cmd+g",
              "cmd+n", "ctrl+cmd+k", "ctrl+alt+j",
          ])
    func shortcutConflictsRejectFixedMenuSequenceRecallAndOccupied(_ spec: String) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let initial = "sequence.split-down = ctrl+cmd+k > d\nrecall-hotkey = ctrl+alt+j\n"
        try initial.write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        let conflict = try #require(Shortcut.parse(spec))

        model.setShortcut(conflict, for: .newTab)
        await model.waitForPendingEdits()
        #expect(model.configuration.keybindings[.newTab] == TerminalCommand.newTab.defaultShortcut)
        #expect(model.saveStatus.kind == .adjusted)
        #expect(model.saveStatus.message == L10n.text("ui.shortcut.conflict"))
        #expect(try String(contentsOf: file, encoding: .utf8) == initial)

        let free = Shortcut("9", [.control, .option, .shift, .command])
        model.setShortcut(free, for: .newTab)
        await model.waitForPendingEdits()
        let reloaded = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        #expect(reloaded.keybindings[.newTab] == free)
        #expect(reloaded.keybindings.sequences[.splitDown] == ShortcutSequence("ctrl+cmd+k > d"))
        #expect(reloaded.recallHotKey == Shortcut("j", [.control, .option]))
    }

    @Test("resetShortcut refuses to reclaim a default owned by a sequence prefix or recall hotkey",
          arguments: ["sequence.split-down = cmd+n > d\n", "recall-hotkey = cmd+n\n"])
    func resetShortcutRejectsSequenceAndRecallClaim(_ line: String) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try ("bind.new-window = \n" + line).write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        model.resetShortcut(.newWindow)
        await model.waitForPendingEdits()
        #expect(store.configuration.keybindings[.newWindow] == nil)
        #expect(model.saveStatus.kind == .adjusted)
        #expect(model.saveStatus.message == L10n.text("ui.shortcut.conflict"))
    }

    struct CaptureCase: Sendable, CustomTestStringConvertible {
        let label: String
        let characters: String
        let modifiers: NSEvent.ModifierFlags
        let keyCode: UInt16
        let physical: Bool
        let expected: Shortcut?
        let expectedRejectionKey: String?

        var testDescription: String { label }
    }

    nonisolated private static let captureCases: [CaptureCase] = [
        .init(label: "symbol cmd+=", characters: "=", modifiers: .command, keyCode: 24,
              physical: false, expected: Shortcut("=", .command), expectedRejectionKey: nil),
        .init(label: "symbol shift+cmd+[", characters: "[", modifiers: [.command, .shift], keyCode: 33,
              physical: false, expected: Shortcut("[", [.command, .shift]), expectedRejectionKey: nil),
        .init(label: "function cmd+F1", characters: String(UnicodeScalar(NSF1FunctionKey)!),
              modifiers: .command, keyCode: 122, physical: false,
              expected: Shortcut(String(UnicodeScalar(NSF1FunctionKey)!), .command), expectedRejectionKey: nil),
        .init(label: "arrow alt+cmd+left", characters: String(UnicodeScalar(NSLeftArrowFunctionKey)!),
              modifiers: [.command, .option], keyCode: 123, physical: false,
              expected: Shortcut.parse("alt+cmd+left"), expectedRejectionKey: nil),
        .init(label: "remapped DEL to delete", characters: "\u{7F}", modifiers: .command, keyCode: 51,
              physical: false, expected: Shortcut.parse("cmd+delete"), expectedRejectionKey: nil),
        .init(label: "remapped backtab to shift+cmd+tab", characters: "\u{19}",
              modifiers: [.command, .shift], keyCode: 48, physical: false,
              expected: Shortcut.parse("shift+cmd+tab"), expectedRejectionKey: nil),
        .init(label: "layout mode keeps AZERTY a", characters: "a", modifiers: .command, keyCode: 12,
              physical: false, expected: Shortcut("a", .command), expectedRejectionKey: nil),
        .init(label: "physical mode maps keyCode 12 to q", characters: "a", modifiers: .command, keyCode: 12,
              physical: true, expected: Shortcut("q", .command), expectedRejectionKey: nil),
        .init(label: "physical mode rejects keypad key", characters: "1", modifiers: .command, keyCode: 83,
              physical: true, expected: nil, expectedRejectionKey: "settings.shortcutKey"),
    ]

    @Test("ShortcutCapture handles symbols, function keys, remapped keys, and physical layout mode",
          arguments: captureCases)
    func captureViewRecordsKeysAcrossModes(_ entry: CaptureCase) throws {
        var completions: [Shortcut?] = []
        var rejections: [String] = []
        let view = ShortcutCapture.CaptureView(
            physical: entry.physical, reject: { rejections.append($0) }, completion: { completions.append($0) })
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: entry.modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: entry.characters,
            charactersIgnoringModifiers: entry.characters, isARepeat: false, keyCode: entry.keyCode))
        view.keyDown(with: event)
        if let expected = entry.expected {
            let followUp = try Self.keyEvent(for: Shortcut("e", .command))
            view.keyDown(with: followUp)
            #expect(completions == [expected])
            #expect(rejections.isEmpty)
        } else {
            #expect(completions.isEmpty)
            let key = try #require(entry.expectedRejectionKey)
            #expect(rejections == [L10n.text(key)])
        }
    }

    @Test("live menu key equivalents track rebind, clear, and reset without disturbing siblings",
          arguments: [
              TerminalCommand.newWindow, .importTerminalSettings, .find,
              .splitRight, .clearScreen, .closeWindow, .increaseFontSize,
          ])
    func menuKeyEquivalentsTrackRebindClearAndReset(_ command: TerminalCommand) throws {
        let menu = try #require(NSApp.mainMenu)
        let items = Self.items(for: command, in: menu)
        try #require(!items.isEmpty)
        let store = ConfigurationStore.shared
        let original = store.configuration.keybindings[command]
        let hadOverride = store.configuration.keybindings.hasOverride(command)
        defer {
            store.update { config in
                if hadOverride { config.keybindings[command] = original } else { config.keybindings.reset(command) }
            }
        }
        let custom = Shortcut("9", [.control, .option, .shift, .command])
        try #require(store.update { $0.keybindings[command] = custom })
        for (item, path) in items {
            #expect(item.keyEquivalent == custom.menuKeyEquivalent, "\(path) rebound key")
            #expect(item.keyEquivalentModifierMask == custom.menuModifierMask, "\(path) rebound mods")
        }
        if command == .find {
            let findNext = Self.shortcuts(in: menu).first {
                $0.item.action == command.action && $0.item.tag == 2
            }
            #expect(findNext?.item.keyEquivalent == "g")
            #expect(findNext?.item.keyEquivalentModifierMask == .command)
        }
        try #require(store.update { $0.keybindings[command] = nil })
        for (item, path) in items {
            #expect(item.keyEquivalent.isEmpty, "\(path) cleared key")
            #expect(item.keyEquivalentModifierMask.isEmpty, "\(path) cleared mods")
        }
        try #require(store.update { $0.keybindings.reset(command) })
        let expected = command.defaultShortcut
        for (item, path) in items {
            #expect(item.keyEquivalent == (expected?.menuKeyEquivalent ?? ""), "\(path) reset key")
            #expect(item.keyEquivalentModifierMask == (expected?.menuModifierMask ?? []), "\(path) reset mods")
        }
    }
}
