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

/// Config-file themes and rebindable shortcuts — both are
/// key families in the config file, so both are tested through the same
/// parse-and-serialise round trip the rest of `Configuration` is.
@Suite struct ThemeAndKeybindingTests {
    // MARK: - Themes

    @Test("a theme defined in the config file is available by name")
    func customThemeIsParsed() throws {
        let (parsed, unknown) = Configuration.parse(
            """
            theme = midnight
            theme.midnight.name = Midnight
            theme.midnight.dark.background = #101018
            theme.midnight.dark.foreground = #e0e0f0
            """)
        #expect(unknown.isEmpty)
        #expect(parsed.customThemes.count == 1)
        let theme = try #require(Theme.named("midnight", in: parsed))
        #expect(theme.displayName == "Midnight")
        #expect(theme.dark.background == Theme.color("#101018"))
        #expect(theme.dark.foreground == Theme.color("#e0e0f0"))
    }

    /// Anything unspecified inherits, so a two-line theme is a legal theme —
    /// requiring all nineteen colours would mean nobody ever writes one.
    @Test("unspecified colours inherit")
    func customThemeInherits() throws {
        let (parsed, _) = Configuration.parse(
            """
            theme.tint.inherit = solarized
            theme.tint.dark.cursor = #ff0000
            """)
        let theme = try #require(Theme.named("tint", in: parsed))
        #expect(theme.dark.cursor == Theme.color("#ff0000"))
        #expect(theme.dark.background == Theme.solarized.dark.background)
        #expect(theme.light.ansi == Theme.solarized.light.ansi)
    }

    @Test("a single ANSI slot can be overridden")
    func customThemeOverridesOneANSISlot() throws {
        let (parsed, _) = Configuration.parse("theme.x.dark.ansi1 = #123456")
        let theme = try #require(Theme.named("x", in: parsed))
        #expect(theme.dark.ansi[1] == Theme.color("#123456"))
        #expect(theme.dark.ansi[2] == Theme.corta.dark.ansi[2])
    }

    @Test("a custom theme survives a write and re-read")
    func customThemeRoundTrips() throws {
        let (parsed, _) = Configuration.parse(
            """
            theme = midnight
            theme.midnight.name = Midnight
            theme.midnight.dark.background = #101018
            """)
        let (reparsed, _) = Configuration.parse(parsed.serialized())
        #expect(reparsed.theme == "midnight")
        let theme = try #require(Theme.named("midnight", in: reparsed))
        #expect(theme.displayName == "Midnight")
        #expect(theme.dark.background == Theme.color("#101018"))
        #expect(theme.dark.ansi == Theme.corta.dark.ansi)
    }

    /// The file writes a theme's table as one `ansi = #…, #…` line. The
    /// comment stripper once cut it at the second `#`, so every slot past
    /// the first fell back to the base theme — invisible above, where the
    /// table *is* the base's.
    @Test("a whole ANSI table survives a write and re-read")
    func ansiTableRoundTrips() throws {
        var lines = ["theme = probe"]
        for index in 0..<16 {
            lines.append("theme.probe.dark.ansi\(index) = #\(String(format: "%02x", 16 + index))3040")
        }
        let (parsed, _) = Configuration.parse(lines.joined(separator: "\n"))
        let written = parsed.serialized()
        #expect(written.contains("theme.probe.dark.ansi = #103040, #113040"))
        let (reparsed, _) = Configuration.parse(written)
        let theme = try #require(Theme.named("probe", in: reparsed))
        #expect(theme.dark.ansi == (0..<16).map { Theme.color("#\(String(format: "%02x", 16 + $0))3040")! })

        // A trailing comment after a list is still a comment.
        let (commented, unknown) = Configuration.parse(
            "theme.c.dark.ansi = #000, #f00 # red\ntheme.c.dark.background = #101018 # deep")
        let commentedTheme = try #require(Theme.named("c", in: commented))
        #expect(unknown.isEmpty)
        #expect(commentedTheme.dark.ansi[1] == Theme.color("#f00"))
        #expect(commentedTheme.dark.background == Theme.color("#101018"))
    }

    @Test("a misspelt theme key makes no theme and is written back as written")
    func misspeltThemeKeyMakesNoTheme() {
        let (parsed, unknown) = Configuration.parse("theme.foo.nmae = x")
        #expect(parsed.customThemes.isEmpty)
        let written = parsed.serialized(preserving: unknown)
        let themeLines = written.split(separator: "\n").filter { $0.hasPrefix("theme.") }
        #expect(themeLines == ["theme.foo.nmae = x"])
    }

    @Test("a theme with one good key and one misspelt one is still that theme")
    func themeKeepsGoodKeysBesideATypo() {
        let (parsed, unknown) = Configuration.parse(
            """
            theme.mine.dark.backgrund = #000000
            theme.mine.dark.background = #101010
            """)
        #expect(parsed.customThemes.map(\.name) == ["mine"])
        #expect(unknown.map(\.0) == ["theme.mine.dark.backgrund"])
    }

    /// A half-typed theme must still render — a config file is hand-edited,
    /// and a bad colour must not black out the terminal. With no field that
    /// applies there is no theme by that name, so the default draws, and the
    /// line waits in the file to be fixed.
    @Test("a malformed colour is preserved, not applied")
    func malformedColourIsKeptAsUnknown() throws {
        let (parsed, unknown) = Configuration.parse("theme.x.dark.background = mauve")
        #expect(unknown.count == 1)
        #expect(Theme.named("x", in: parsed) == nil)
        let (mixed, mixedUnknown) = Configuration.parse(
            "theme.x.dark.background = mauve\ntheme.x.dark.foreground = #ffffff")
        #expect(mixedUnknown.count == 1)
        let theme = try #require(Theme.named("x", in: mixed))
        #expect(theme.dark.background == Theme.corta.dark.background)
    }

    @Test("both hex notations parse, and round-trip")
    func colourNotations() {
        #expect(Theme.color("#f00") == Theme.color("#ff0000"))
        #expect(Theme.color("ff0000") == Theme.color("#ff0000"))
        #expect(Theme.color("#12345") == nil)
        #expect(Theme.hex(Theme.color("#1a2b3c")!) == "#1a2b3c")
    }

    // MARK: - Shortcuts

    @Test("a shortcut parses and writes back as it was typed")
    func shortcutRoundTrips() throws {
        let shortcut = try #require(Shortcut.parse("cmd+shift+d"))
        #expect(shortcut.key == "d")
        #expect(shortcut.modifiers == [.command, .shift])
        #expect(shortcut.text == "shift+cmd+d")
        #expect(Shortcut.parse(shortcut.text) == shortcut)
    }

    @Test("named keys parse")
    func namedKeys() throws {
        let up = try #require(Shortcut.parse("ctrl+alt+up"))
        #expect(up.modifiers == [.control, .option])
        #expect(up.key == String(UnicodeScalar(NSUpArrowFunctionKey)!))
        #expect(up.text == "ctrl+alt+up")
    }

    @Test("nonsense does not parse")
    func rejectsNonsense() {
        #expect(Shortcut.parse("") == nil)
        #expect(Shortcut.parse("hyper+d") == nil)
        #expect(Shortcut.parse("cmd+notakey") == nil)
    }

    @Test func incompleteBindingsCannotBecomePlusShortcuts() {
        for text in ["cmd+", "ctrl+cmd+", "bogus+", "d+"] {
            #expect(Shortcut.parse(text) == nil)
            #expect(ShortcutSequence("ctrl+cmd+k > " + text) == nil)
        }
        for text in ["+", "cmd++", "ctrl+cmd++"] {
            #expect(Shortcut.parse(text)?.text == text)
        }
        #expect(ShortcutSequence("ctrl+cmd+k > +")?.suffix == Shortcut("+", []))
    }

    /// AppKit takes an uppercase key equivalent to *mean* shift; setting both
    /// makes a menu item render "⇧⇧".
    @Test("a shifted letter becomes an uppercase key equivalent")
    func menuFormFoldsShiftIntoTheLetter() throws {
        let shortcut = try #require(Shortcut.parse("cmd+shift+d"))
        #expect(shortcut.menuKeyEquivalent == "D")
        #expect(shortcut.menuModifierMask == [.command])
    }

    @Test("a binding from the config file overrides the default")
    func bindingOverridesDefault() {
        let (parsed, unknown) = Configuration.parse("bind.split-right = ctrl+s")
        #expect(unknown.isEmpty)
        #expect(parsed.keybindings[.splitRight] == Shortcut.parse("ctrl+s"))
        // Untouched commands keep their defaults, so a changed default still
        // reaches a user who never overrode it.
        #expect(parsed.keybindings[.newTab] == TerminalCommand.newTab.defaultShortcut)
    }

    /// Unbinding has to stick: a user who took ⌘W away because a TUI wants it
    /// must not have it handed back.
    @Test("an empty binding removes the shortcut")
    func emptyBindingUnbinds() {
        let (parsed, _) = Configuration.parse("bind.close = ")
        #expect(parsed.keybindings[.close] == nil)
        let (reparsed, _) = Configuration.parse(parsed.serialized())
        #expect(reparsed.keybindings[.close] == nil)
    }

    @Test("only overridden bindings are written back")
    func onlyOverridesAreSerialized() {
        var configuration = Configuration()
        configuration.keybindings[.find] = Shortcut.parse("cmd+e")
        let text = configuration.serialized()
        #expect(text.contains("bind.find = cmd+e"))
        #expect(!text.contains("bind.new-tab"))
    }

    // MARK: - Matching a key event

    @Test @MainActor func recordingRejectsBareKeysWithoutCommittingOrSwallowingEscape() {
        var messages: [String] = []
        var completions: [Shortcut?] = []
        for cancel in [true, false] {
            let capture = ShortcutCapture.CaptureView(
                physical: false, reject: { messages.append($0) }, completion: { completions.append($0) })
            capture.keyDown(with: Self.event("a"))
            capture.keyDown(with: Self.event("ab", modifiers: .command))
            capture.keyDown(with: cancel ? Self.event("", keyCode: 53) : Self.event("d", modifiers: .command))
            capture.keyDown(with: Self.event("e", modifiers: .command))
        }
        #expect(completions == [nil, Shortcut("d", .command)])
        let reasons = [L10n.text("settings.shortcutModifier"), L10n.text("settings.shortcutKey")]
        #expect(messages == reasons + reasons)
    }

    private static func event(
        _ characters: String, ignoring: String? = nil,
        modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: ignoring ?? characters, isARepeat: false,
            keyCode: keyCode)!
    }

    /// `matches` is what stops a rebound command leaving its old key behind:
    /// the modifiers must be exactly the shortcut's, not merely include them.
    @Test("a shortcut matches its own keystroke and nothing else")
    func shortcutMatchesExactly() throws {
        let commandV = try #require(Shortcut.parse("cmd+v"))
        #expect(commandV.matches(Self.event("v", modifiers: .command)))
        #expect(!commandV.matches(Self.event("v")))
        // The bug: a `contains(.command)` test called ⌘⇧V and ⌥⌘V pastes too.
        #expect(!commandV.matches(Self.event("V", ignoring: "V", modifiers: [.command, .shift])))
        #expect(!commandV.matches(Self.event("√", ignoring: "v", modifiers: [.command, .option])))
    }

    /// AppKit hands a shifted letter over uppercased, and modifiers AppKit
    /// sets for its own reasons (`.function`, `.numericPad`, Caps Lock) are
    /// not part of the notation and must not defeat a match.
    @Test("a shifted letter and AppKit's incidental flags still match")
    func shortcutMatchingNormalises() throws {
        let shifted = try #require(Shortcut.parse("cmd+shift+d"))
        #expect(shifted.matches(Self.event("D", ignoring: "D", modifiers: [.command, .shift])))
        let up = try #require(Shortcut.parse("cmd+up"))
        let scalar = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        #expect(
            up.matches(
                Self.event(
                    scalar, modifiers: [.command, .function, .numericPad], keyCode: 126)))
        #expect(
            up.matches(
                Self.event(
                    scalar, modifiers: [.command, .capsLock, .function], keyCode: 126)))
    }

    @Test("every command has a distinct config key and a title")
    func commandTableIsWellFormed() {
        let keys = Set(TerminalCommand.allCases.map(\.configurationKey))
        #expect(keys.count == TerminalCommand.allCases.count)
        for command in TerminalCommand.allCases {
            #expect(!command.title.isEmpty)
        }
    }

    // MARK: - The palette's filter

    @Test("an abbreviation finds the command it abbreviates")
    func paletteFuzzyMatching() throws {
        let split = try #require(
            CommandPaletteModel.score("split pane right", query: "spr"))
        let unrelated = CommandPaletteModel.score("copy", query: "spr")
        #expect(unrelated == nil)
        #expect(split > 0)
    }

    @Test("a shorter title wins a tie")
    func paletteRanksShorterTitlesFirst() throws {
        let short = try #require(CommandPaletteModel.score("copy", query: "cop"))
        let long = try #require(CommandPaletteModel.score("copy on select", query: "cop"))
        #expect(short > long)
    }
}

extension ThemeAndKeybindingTests {
    /// A command run from the palette is listed twice while browsing — under
    /// Recent and in its group. Keyed by command, the two rows shared an id
    /// and the arrow keys, stepping onto the second, jumped back to the
    /// first, so nothing below it could be reached.
    @Test("the arrow keys get past a command listed under Recent")
    @MainActor func paletteArrowKeysPassARecentCommand() throws {
        let model = CommandPaletteModel()
        let recent = try #require(model.rows.compactMap(\.command).dropFirst(3).first)
        model.select(try #require(model.rows.first { $0.command == recent }))
        model.runSelected()
        model.reset()

        let ids = model.rows.map(\.id)
        #expect(Set(ids).count == ids.count, "every row has its own id")
        #expect(model.rows.filter { $0.command == recent }.count == 2)

        let commandRows = model.rows.filter { $0.command != nil && $0.selectable }
        var visited = [try #require(model.selectedRowID)]
        for _ in 1..<commandRows.count {
            model.moveSelection(by: 1)
            visited.append(try #require(model.selectedRowID))
        }
        #expect(visited == commandRows.map(\.id), "each step lands on the next command row")
    }

    /// A command its window would refuse ran anyway and failed silently.
    @Test("a command the window would refuse is listed disabled and cannot run")
    @MainActor func paletteDisablesUnavailableCommands() throws {
        let model = CommandPaletteModel()
        model.isCommandAvailable = { $0 != .newTab }
        model.reset()
        model.query = TerminalCommand.newTab.rawValue
        let row = try #require(model.rows.first { $0.command == .newTab })
        #expect(!row.selectable)
        var ran: [TerminalCommand] = []
        model.onRun = { ran.append($0) }
        model.select(row)
        model.runSelected()
        #expect(!ran.contains(.newTab))
    }

    /// Availability is read from the window behind the palette: the palette,
    /// key while it is up, answers `performClose:` itself.
    @Test("availability follows the window's responder chain and its validation")
    @MainActor func paletteAvailabilityUsesTheWindowsChain() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        #expect(CommandPaletteController.isAvailable(#selector(NSWindow.performClose(_:)), in: window))
        #expect(!CommandPaletteController.isAvailable(NSSelectorFromString("noSuchCortaAction:"), in: window))
        #expect(!CommandPaletteController.isAvailable(#selector(NSWindow.performClose(_:)), in: nil)
            || NSApp.responds(to: #selector(NSWindow.performClose(_:))))
    }

    @Test("a cleared query selects the top row, not a copy further down")
    @MainActor func paletteClearedQuerySelectsTheTop() throws {
        let model = CommandPaletteModel()
        let command = try #require(model.rows.compactMap(\.command).dropFirst(3).first)
        model.select(try #require(model.rows.first { $0.command == command }))
        model.runSelected()
        model.reset()
        model.query = command.title
        #expect(model.selectedCommand == command)
        model.query = ""
        #expect(model.selectedRowID == model.rows.first { $0.command != nil }?.id)
        #expect(model.selectedRowID == "recent-" + command.rawValue)
    }

    @Test("sending to an agent pane is searchable and bindable without default shortcuts")
    @MainActor func agentPaneBindings() {
        let model = CommandPaletteModel()
        for command in [TerminalCommand.sendSelectionToAgent, .sendCommandOutputToAgent] {
            #expect(command.defaultShortcut == nil)
            #expect(TerminalCommand(rawValue: command.rawValue) == command)
            model.query = command.title
            #expect(model.rows.contains { $0.command == command && $0.selectable })
        }
    }

    @Test("a title match outranks a config-name match, however long the query")
    @MainActor func paletteTitleMatchesLead() {
        let model = CommandPaletteModel()
        for command in TerminalCommand.allCases {
            model.query = command.rawValue
            let rows = model.rows.compactMap(\.command)
            let titleMatches = rows.map {
                CommandPaletteModel.score($0.title.lowercased(), query: command.rawValue) != nil
            }
            // Every title match comes before every other match.
            #expect(titleMatches == titleMatches.sorted { $0 && !$1 }, "\(command.rawValue)")
        }
    }

    @Test("a group name or config name finds its commands")
    @MainActor func paletteMatchesGroupAndConfigNames() throws {
        let model = CommandPaletteModel()
        model.query = TerminalCommand.newTab.rawValue
        #expect(model.rows.first?.command == .newTab)
        model.query = CommandCategory.panes.title
        let found = Set(model.rows.compactMap(\.command))
        let panes = TerminalCommand.allCases.filter { $0.category == .panes && $0.isOfferedInPalette }
        #expect(!panes.isEmpty)
        #expect(Set(panes).isSubset(of: found))
        // The selection follows the query onto a row that exists.
        let selected = try #require(model.selectedRowID)
        #expect(model.rows.contains { $0.id == selected })
    }

    // MARK: - New scalar settings

    /// `option-as-meta` must parse as well as serialise: a key without a
    /// parse case reads back as "unknown key" and the setting never
    /// applies. The
    /// round trip is what catches a write-only key.
    @Test("option-as-meta round-trips through the config file")
    func optionAsMetaRoundTrips() {
        let (parsed, unknown) = Configuration.parse("option-as-meta = true")
        #expect(unknown.isEmpty)
        #expect(parsed.optionAsMeta)
        #expect(parsed.serialized().contains("option-as-meta = true"))
        let (reparsed, reunknown) = Configuration.parse(parsed.serialized())
        #expect(reunknown.isEmpty)
        #expect(reparsed.optionAsMeta)
        // The default stays off: ⌥ is text input on macOS.
        #expect(!Configuration().optionAsMeta)
    }

    @Test("the new terminal and window settings round-trip")
    func newSettingsRoundTrip() {
        var configuration = Configuration()
        configuration.optionAsMeta = true
        // The non-default: copy-on-select ships on.
        configuration.copyOnSelect = false
        configuration.linkActivation = .click
        configuration.allowClipboardWrite = true
        configuration.restoreWindows = false
        configuration.confirmClose = false
        let (reparsed, _) = Configuration.parse(configuration.serialized())
        #expect(reparsed == configuration)
    }

    /// The bug this replaced: Settings wrote `bell` to the config file while
    /// the bell itself read a `UserDefaults` key, so the setting did nothing.
    @Test("the bell mode comes from the config file")
    func bellRoundTrips() {
        let (parsed, _) = Configuration.parse("bell = audible")
        #expect(parsed.bell == .audible)
        #expect(parsed.serialized().contains("bell = audible"))
    }
}

@MainActor struct TerminalFeedbackTests {
    @Test func canvasStaysOpaqueAcrossAppearanceChanges() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let controller = TerminalWindowController(window: window)
        let before = TerminalColorPalette.activeVariant
        defer { TerminalColorPalette.apply(before) }
        for variant in [Theme.corta.light, Theme.corta.dark, Theme.solarized.light] {
            TerminalColorPalette.apply(variant)
            controller.applyCanvasAppearance()
            #expect(window.isOpaque)
            #expect(window.backgroundColor.alphaComponent == 1)
            // The titlebar band is the opaque window background, derived from
            // the theme's colour, and carries no title text (D24, amended).
            #expect(window.titlebarAppearsTransparent)
            #expect(window.titleVisibility == .hidden)
            // The band is the window's ground, the gaps' colour (D30).
            let ground = PaneSurfaceView.gutterColor.usingColorSpace(.sRGB)
            let background = window.backgroundColor.usingColorSpace(.sRGB)
            #expect(abs((background?.redComponent ?? -1) - (ground?.redComponent ?? -2)) < 0.002)
        }
    }

    @Test func customTabTitleSurvivesStateEncoding() throws {
        var state = WindowState(frame: WindowState.Frame(NSRect(x: 0, y: 0, width: 900, height: 600)),
                                layout: .pane(directory: nil))
        state.customTabTitle = "Production"
        let restored = try JSONDecoder().decode(WindowState.self, from: JSONEncoder().encode(state))
        #expect(restored.customTabTitle == "Production")
        #expect(restored == state)
    }

    @Test func existingThemesAndCustomOverridesRemainAvailable() {
        let config = Configuration.parse("theme.solarized.dark.background = #123456").configuration
        let themes = Theme.all(in: config)
        #expect(Set(themes.map(\.name)) == ["corta", "solarized", "mono"])
        #expect(themes.first(where: { $0.name == "solarized" })?.dark.background == Theme.color("#123456"))
    }
}
