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
import Foundation

/// Everything the settings page can change, and the file format it is
/// stored in.
///
/// One file is the source of truth (D10): the settings page edits and
/// re-reads it, and a hand-edit is as valid as a click, which is why this
/// type owns both values and serialisation.
///
/// `key = value` per line, `#` to end of line for comments — except a `#`
/// opening a value, which is a colour. Unknown keys survive a write, so a
/// newer Corta's file round-trips through an older one. Structured keys use
/// dotted prefixes: `theme.<name>.…`, `preset.<name>.…` and
/// `bind.<command>`.
nonisolated struct Configuration: Equatable, Sendable {
    enum PasteWarning: String, CaseIterable, Sendable {
        case dangerous, always, off
    }

    /// Which of a theme's two variants is live.
    enum Appearance: String, CaseIterable, Sendable {
        /// Follow macOS, switching live when the system does.
        case auto
        case light, dark
    }

    /// What it takes to open a link.
    enum LinkActivation: String, CaseIterable, Sendable {
        /// ⌘-click: the modifier is the confirmation.
        case command
        /// A plain click opens it and hovering underlines it; a drag still
        /// selects.
        case click
    }

    enum CursorShape: String, CaseIterable, Sendable {
        case block, bar, underline

        func style(blinking: Bool) -> CursorStyle {
            switch self {
            case .block: blinking ? .blinkingBlock : .block
            case .bar: blinking ? .blinkingBar : .bar
            case .underline: blinking ? .blinkingUnderline : .underline
            }
        }
    }

    /// The primary face's weight. A family without the face asked for draws
    /// its Regular; bold is always a step heavier (`TerminalFont.variant`).
    enum FontWeight: String, CaseIterable, Sendable {
        case light, regular, medium

        var systemWeight: NSFont.Weight {
            switch self {
            case .light: .light
            case .regular: .regular
            case .medium: .medium
            }
        }

        /// `NSFontManager`'s 0–15 scale: 3 light, 5 regular, 6 medium.
        var managerWeight: Int {
            switch self {
            case .light: 3
            case .regular: 5
            case .medium: 6
            }
        }
    }

    /// East Asian Ambiguous scalars (UAX #11) — `±`, `§`, Greek and Cyrillic,
    /// box drawing — as one cell or two.
    enum AmbiguousWidth: String, CaseIterable, Sendable {
        case narrow, wide
    }

    /// Whether emoji draw from Apple Color Emoji or, where another installed
    /// face has the scalar, as monochrome text.
    enum EmojiRendering: String, CaseIterable, Sendable {
        case color, monochrome
    }

    enum InputSourceIndicatorMode: String, CaseIterable, Sendable {
        case auto, always, off
    }

    enum InputSourceIndicatorPosition: String, CaseIterable, Sendable {
        case toolbar, prompt
    }

    var inputSourceIndicatorPosition: InputSourceIndicatorPosition = .toolbar
    var inputSourceIndicator: InputSourceIndicatorMode = .auto
    /// Empty uses the subtle appearance-aware default styling.
    var inputSourceDirectColor: String = ""
    var inputSourceIMEColor: String = ""

    var statusBar = false
    var statusItems: Set<SystemMetrics.Item> = Set(SystemMetrics.Item.allCases)
    var statusNetworkInterface = "auto"
    var cursorShape: CursorShape = .block
    var cursorBlink: Bool = false
    var fontFamily: String = Configuration.systemFontFamily
    /// The family Chinese, Japanese and Korean are drawn in, first in the
    /// fallback; `automaticCJKFontFamily` follows the system language.
    var cjkFontFamily: String = Configuration.automaticCJKFontFamily
    var fontSize: Double = 13
    var fontWeight: FontWeight = .regular
    /// The line, as a multiple of the font size; a face that declares a
    /// taller one keeps it (`CellMetrics`).
    var lineSpacing: Double = Double(CellMetrics.defaultLineSpacing)
    /// Characters the font lacks come from other fonts; off, they draw as
    /// the missing-glyph box.
    var fontFallback: Bool = true
    var ambiguousWidth: AmbiguousWidth = .narrow
    var emojiRendering: EmojiRendering = .color
    /// The light appearance's theme, and the dark one's too unless
    /// `darkTheme` names another.
    var theme: String = Theme.corta.name
    /// The dark appearance's theme when it is not `theme`.
    var darkTheme: String?
    var appLanguage: AppLanguage = .system
    var appearance: Appearance = .auto
    var scrollbackLines: Int = 10_000
    /// Caps `CommandRecordStore`'s structured command records per session,
    /// separately from `scrollbackLines`.
    var commandHistoryLimit: Int = CommandRecordStore.defaultCapacity
    /// The grid a new window opens with, in cells, so it holds across font
    /// changes.
    var columns: Int = 120
    var rows: Int = 30
    var bell: BellMode = .visual
    var notifyOnLongTask: Bool = false
    var notifyFromPrograms = false
    var agentStatus = true
    /// Additional comma-separated foreground executable names.
    var agentProcesses = ""
    /// Seconds a command must run before its finish is worth a notification.
    var notificationThreshold: Double = 30
    /// A finished selection goes straight to the pasteboard, as on X11. On by
    /// default because it is not silent: the pane shows a toast
    /// (`TerminalView.showToast`).
    var copyOnSelect: Bool = true
    /// Automatic copies stay on this Mac unless the user explicitly opts out.
    var copyOnSelectLocalOnly = true
    var serverEnvironments = ServerEnvironments()
    /// Content warnings also apply when the child enabled bracketed paste.
    var pasteWarning: PasteWarning = .dangerous

    /// Both enabled spellings share one picker item. Preserve the file's spelling
    /// until the user actually switches protection off.
    var warnsOnPaste: Bool {
        get { pasteWarning != .off }
        set {
            if newValue != warnsOnPaste { pasteWarning = newValue ? .dangerous : .off }
        }
    }

    /// See `LinkActivation`.
    var linkActivation: LinkActivation = .command
    enum MouseOverrideModifier: String, CaseIterable, Sendable {
        case option, shift, control

        var flags: NSEvent.ModifierFlags {
            switch self {
            case .option: return .option
            case .shift: return .shift
            case .control: return .control
            }
        }

        var symbol: String {
            switch self {
            case .option: return "⌥"
            case .shift: return "⇧"
            case .control: return "⌃"
            }
        }
    }
    var mouseOverrideModifier: MouseOverrideModifier = .option
    /// ⌥ sends ESC plus the base character, as readline expects. Off by
    /// default: on a Mac, Option types é, ø and dead keys.
    var optionAsMeta: Bool = false
    var leftOption: OptionBehavior = .inherit
    var rightOption: OptionBehavior = .inherit
    var recallHotKey: Shortcut?

    /// Case-sensitive search. The search bar's toggle writes it, so the choice
    /// survives a restart.
    var searchCaseSensitive: Bool = false

    /// Regex search; the bar's toggle writes it too.
    var searchRegex: Bool = false

    /// Opens a `path:line` reference, substituting `{file}`, `{line}` and
    /// `{column}`. Empty disables opening output-derived files.
    var openFileCommand: String = ""

    /// Whether an `open-file-command` template can run: empty, or an absolute
    /// executable path with only known placeholders (unknown ones would pass
    /// through literally). Splits on any whitespace, as `openFileArguments`
    /// does, so a tab can't pass here and fail at `Process.run`.
    static func isUsableOpenFileCommand(_ template: String) -> Bool {
        // A newline would serialise as a second config line — a stray key. The
        // settings field takes pastes, so trimming isn't enough.
        guard !template.contains(where: \.isNewline), commentStart(in: template) == nil else { return false }
        let parts = template.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let executable = parts.first else { return true }
        guard executable.hasPrefix("/") else { return false }
        let known = ["{file}", "{line}", "{column}"]
        for part in parts {
            var rest = part
            while let open = rest.firstIndex(of: "{") {
                guard let close = rest[open...].firstIndex(of: "}") else { return false }
                guard known.contains(String(rest[open...close])) else { return false }
                rest = String(rest[rest.index(after: close)...])
            }
        }
        return true
    }
    /// Whether OSC 52 may write the pasteboard. Off by default
    /// (`SECURITY.md` §2.6): any output could plant `rm -rf ~` for a later
    /// paste. It is the only clipboard route inside tmux or ssh; reading stays
    /// unavailable under every setting (§6).
    var allowClipboardWrite: Bool = false
    /// Whether visited directories (OSC 7) are kept for the directory
    /// switcher. On by default: nothing leaves the app. The history lives in
    /// `DirectoryHistory`'s own file; clearing it is a Settings action.
    var directoryHistory: Bool = true
    var directoryCompletion: Bool = true
    var historySuggestions: Bool = true
    var commandStatusMarks: Bool = true
    /// Reopen last run's windows, splits and directories.
    var restoreWindows: Bool = true
    var restoreSSHDestinations = false
    /// Whether Corta runs its opt-in local Unix socket IPC server and injects
    /// the bundled `corta` CLI into newly spawned shells' `PATH`. Off by
    /// default so users who do not need simulator control get zero sockets,
    /// zero env vars, and zero temporary files.
    var simulatorCLI: Bool = false
    var androidPerformance: AndroidPerformance = .compact
    var simulatorCLICapture = true
    var simulatorCLIInput = true
    var simulatorCLIInstall = true
    var simulatorCLIShutdown = false
    /// Ask before closing a pane with a running child process.
    var confirmClose: Bool = true
    /// Share the room equally as panes open and close, keeping placed dividers.
    var autoBalancePanes: Bool = false
    /// The pointer entering a pane focuses it.
    var focusFollowsMouse: Bool = false
    /// Offer Split Pane Along Longer Side; ⌘D and ⇧⌘D never change.
    var bestFitSplit: Bool = false
    /// Sparkle's background check (`SUScheduledCheckInterval`); Check for
    /// Updates… works either way.
    var updateAutoCheck: Bool = true
    /// Offer to move Corta into /Applications (`ApplicationsFolderMover`);
    /// off once the user moves it or declines.
    var suggestApplicationsFolder: Bool = true

    /// Secure Keyboard Entry while a Corta window is key (`SecureInput`). Off
    /// by default: it also blocks accessibility tools and text expanders.
    var secureKeyboardEntry: Bool = false

    /// Themes defined in the config file itself, in file order.
    var customThemes: [Theme] = []

    /// Presets, in file order, which is menu order.
    var presets: [Preset] = []
    var keybindings = Keybindings()

    /// Means `NSFont.monospacedSystemFont`, tracking the OS.
    static let systemFontFamily = "system"

    /// Means the CJK face for the system language (`TerminalFont.CJKLead`).
    static let automaticCJKFontFamily = "auto"

    // MARK: - Parsing

    /// Retired feature keys are accepted only to migrate older config files.
    /// They have no runtime state and are not written back on the next save.
    private static let retiredKeys: Set<String> = [
        "quick-terminal", "quick-terminal-key", "quick-terminal-position",
        "quick-terminal-screen", "quick-terminal-width", "quick-terminal-height", "bind.quick-terminal",
    ]

    /// Parses a config file. Bad lines are skipped, never fatal. Returns the
    /// keys it did not recognise, including recognised keys with unparseable
    /// values (`font-size = banana`), so `serialized(preserving:)` writes them
    /// back untouched.
    static func parse(_ text: String) -> (configuration: Configuration, unknown: [(String, String)]) {
        var configuration = Configuration()
        var unknown: [(String, String)] = []
        // Theme keys accumulate into drafts resolved after the whole file, so a
        // theme can inherit from one defined further down.
        var themeDrafts: [String: ThemeDraft] = [:]
        var themeOrder: [String] = []
        var presetDrafts: [String: Preset] = [:]
        var presetOrder: [String] = []
        // Each preset's applied lines, as written: a preset that turns out
        // unusable is kept in the file verbatim, not dropped by the next save.
        var presetLines: [String: [(String, String)]] = [:]
        // Swift treats CRLF as one Character. Normalize before checking the
        // legacy header too, leaving the store's original bytes intact for undo.
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var notificationMigration = ProgramNotificationMigration(generated: text.hasPrefix(Self.generatedHeader))
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let line = keyAndValue(of: rawLine) else { continue }
            let key = line.key
            let value = line.value
            notificationMigration.observe(key: key, line: rawLine)
            if Self.retiredKeys.contains(key) { continue }
            if key.hasPrefix("theme.") {
                if applyThemeKey(key, value: value, drafts: &themeDrafts, order: &themeOrder) { continue }
                unknown.append((key, value))
            } else if key.hasPrefix("preset.") {
                if let name = applyPresetKey(key, value: value, drafts: &presetDrafts, order: &presetOrder) {
                    presetLines[name, default: []].append((key, value))
                    continue
                }
                unknown.append((key, value))
            } else if configuration.keybindings.read(key, value: value) {
                continue
            } else if Self.scalarKeys[key]?.read(&configuration, value) != true {
                // Not ours, or a value that does not parse: the line survives
                // verbatim for the user to fix. A parseable out-of-range value
                // is clamped and rewritten canonically.
                unknown.append((key, value))
            }
        }
        configuration.notifyFromPrograms = configuration.notifyFromPrograms && !notificationMigration.shouldDisable
        configuration.customThemes = themeOrder.compactMap { themeDrafts[$0]?.resolved() }
        let presets = resolvePresets(presetOrder.compactMap { presetDrafts[$0] }, lines: presetLines)
        configuration.presets = presets.usable
        unknown.append(contentsOf: presets.keptLines)
        return (configuration, unknown)
    }

    /// An empty preset, or one with a relative shell or directory, is a typo
    /// that would fail at spawn: not offered, but its lines survive a save
    /// for the user to fix, as an unknown key's do.
    private static func resolvePresets(
        _ drafts: [Preset], lines: [String: [(String, String)]]
    ) -> (usable: [Preset], keptLines: [(String, String)]) {
        var usable: [Preset] = []
        var kept: [(String, String)] = []
        for preset in drafts {
            if preset.isUsable {
                usable.append(preset)
            } else {
                kept.append(contentsOf: lines[preset.name] ?? [])
            }
        }
        return (usable, kept)
    }

    /// A `key = value` line's two sides, its trailing comment dropped; nil
    /// for a blank line, a comment line, or a line with no key.
    private static func keyAndValue(of rawLine: Substring) -> (key: String, value: String)? {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        // Split key from value before stripping comments, so a value's leading
        // `#` stays a colour (`background = #101018`).
        guard !line.isEmpty, !line.hasPrefix("#"), let separator = line.firstIndex(of: "=")
        else { return nil }
        let key = line[..<separator].trimmingCharacters(in: .whitespaces)
        var value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        let shortcut = key.hasPrefix("bind.") || key.hasPrefix("sequence.") || key == "recall-hotkey"
        if let comment = commentStart(in: value, allowColorsAfterComma: !shortcut) {
            value = String(value[..<comment]).trimmingCharacters(in: .whitespaces)
        }
        guard !key.isEmpty else { return nil }
        return (key, value)
    }

}

// MARK: - Custom themes

nonisolated extension Configuration {

    /// A theme under construction; unset fields inherit.
    private struct ThemeDraft {
        var name: String
        var displayName: String?
        /// The built-in to start from: `theme.<name>.inherit = solarized`.
        var inherit: String?
        var dark = VariantDraft()
        var light = VariantDraft()

        struct VariantDraft {
            var foreground: SIMD4<Float>?
            var background: SIMD4<Float>?
            var cursor: SIMD4<Float>?
            /// Sparse: a theme may override one slot.
            var ansi: [Int: SIMD4<Float>] = [:]
        }

        func resolved() -> Theme {
            let base = inherit.flatMap(Theme.named(_:)) ?? .corta
            return Theme(
                name: name,
                displayName: displayName ?? name,
                dark: Self.resolve(dark, base: base.dark),
                light: Self.resolve(light, base: base.light))
        }

        private static func resolve(_ draft: VariantDraft, base: Theme.Variant) -> Theme.Variant {
            var ansi = base.ansi
            for (index, color) in draft.ansi where index >= 0 && index < ansi.count {
                ansi[index] = color
            }
            return Theme.Variant(
                foreground: draft.foreground ?? base.foreground,
                background: draft.background ?? base.background,
                cursor: draft.cursor ?? base.cursor,
                ansi: ansi)
        }
    }

    /// `preset.<name>.<field>`: the preset's name when the field applied.
    /// Unknown fields return nil and survive the write, as theme keys do;
    /// a name only ever given unknown fields makes no preset.
    private static func applyPresetKey(
        _ key: String, value: String, drafts: inout [String: Preset], order: inout [String]
    ) -> String? {
        let rest = key.dropFirst("preset.".count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        let name = String(rest[rest.startIndex..<dot])
        let field = String(rest[rest.index(after: dot)...])
        guard !name.isEmpty, !field.isEmpty else { return nil }
        var draft = drafts[name] ?? Preset(name: name)
        guard draft.apply(field: field, value: value) else { return nil }
        if drafts[name] == nil { order.append(name) }
        drafts[name] = draft
        return name
    }

    /// `theme.<name>.<field>` and `theme.<name>.<dark|light>.<field>`;
    /// false for an unknown shape, which survives the round trip.
    private static func applyThemeKey(
        _ key: String, value: String, drafts: inout [String: ThemeDraft], order: inout [String]
    ) -> Bool {
        let parts = key.split(separator: ".").map(String.init)
        guard parts.count >= 3 else { return false }
        let name = parts[1]
        guard !name.isEmpty else { return false }
        // Registered only once a field applies: a misspelt key made a theme
        // of its own, written out in full by the next save.
        var draft = drafts[name] ?? ThemeDraft(name: name)
        let applied: Bool
        if parts.count == 3 {
            switch parts[2] {
            case "name":
                draft.displayName = value
                applied = true
            case "inherit":
                draft.inherit = value
                applied = true
            default:
                applied = false
            }
        } else if parts.count == 4, let isDark = variantIsDark(parts[2]) {
            applied =
                isDark
                ? applyVariantField(parts[3], value: value, into: &draft.dark)
                : applyVariantField(parts[3], value: value, into: &draft.light)
        } else {
            applied = false
        }
        guard applied else { return false }
        if drafts[name] == nil { order.append(name) }
        drafts[name] = draft
        return true
    }

    /// Where a trailing comment starts. A `#` that opens the value or
    /// follows a comma is a colour: `ansi = #000, #f00` is a list, and
    /// cutting it at the second `#` kept only its first slot — which a theme
    /// the editor wrote and read back then lost.
    static func commentStart(in value: String, allowColorsAfterComma: Bool = true) -> String.Index? {
        var previous: Character?
        for index in value.indices {
            let character = value[index]
            if character == "#", index != value.startIndex, !allowColorsAfterComma || previous != "," { return index }
            if !character.isWhitespace { previous = character }
        }
        return nil
    }

    private static func variantIsDark(_ text: String) -> Bool? {
        switch text {
        case "dark": return true
        case "light": return false
        default: return nil
        }
    }

    private static func applyVariantField(
        _ field: String, value: String, into draft: inout ThemeDraft.VariantDraft
    ) -> Bool {
        if field == "ansi" {
            // Comma-separated; a shorter list is a prefix (`ansi = #000, #f00`).
            guard let colors = Theme.ansiColors(value) else { return false }
            for (index, color) in colors.enumerated() { draft.ansi[index] = color }
            return true
        }
        if field.hasPrefix("ansi"), let index = Int(field.dropFirst("ansi".count)) {
            guard (0..<16).contains(index), let color = Theme.color(value) else { return false }
            draft.ansi[index] = color
            return true
        }
        guard let color = Theme.color(value) else { return false }
        switch field {
        case "foreground": draft.foreground = color
        case "background": draft.background = color
        case "cursor": draft.cursor = color
        default: return false
        }
        return true
    }

    // MARK: - Writing

    private static let generatedHeader = "# Corta configuration.\n#\n"
        + "# This file is the single source of truth. The settings page edits it,\n"
        + "# and an edit made here is picked up while Corta is running.\n"

    /// The file text, with a header saying hand-edits are picked up, so no
    /// one looks for a hidden second store.
    func serialized(preserving unknown: [(String, String)] = []) -> String {
        var lines = Self.generatedHeader.dropLast().split(
            separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (heading, keys) in Self.scalarSections {
            lines.append("")
            lines.append(heading)
            for key in keys { lines.append("\(key.name) = \(key.write(self))") }
        }
        if !presets.isEmpty {
            lines.append("")
            lines.append("# Presets: a shell, a directory and a few variables.")
            for preset in presets { lines.append(contentsOf: preset.serializedLines) }
        }
        if !customThemes.isEmpty {
            lines.append("")
            lines.append("# Themes defined here. Anything left out is inherited from")
            lines.append("# `theme.<name>.inherit`, or from the built-in `corta` theme.")
            for theme in customThemes { lines.append(contentsOf: Self.themeLines(theme)) }
        }
        let overrides = keybindings.overriddenCommands
        if !overrides.isEmpty {
            lines.append("")
            lines.append("# Keyboard shortcuts. An empty value removes the binding.")
            for (command, shortcut) in overrides {
                lines.append("\(command.configurationKey) = \(shortcut?.text ?? "")")
            }
        }
        lines.append(contentsOf: keybindings.sequenceLines)
        if !unknown.isEmpty {
            lines.append("")
            lines.append("# Written by a different version of Corta and kept verbatim.")
            for (key, value) in unknown { lines.append("\(key) = \(value)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// One theme, written in full: the sparse original can't be recovered
    /// after resolution.
    private static func themeLines(_ theme: Theme) -> [String] {
        var lines = ["", "theme.\(theme.name).name = \(theme.displayName)"]
        for (label, variant) in [("dark", theme.dark), ("light", theme.light)] {
            let prefix = "theme.\(theme.name).\(label)"
            lines.append("\(prefix).foreground = \(Theme.hex(variant.foreground))")
            lines.append("\(prefix).background = \(Theme.hex(variant.background))")
            lines.append("\(prefix).cursor = \(Theme.hex(variant.cursor))")
            lines.append("\(prefix).ansi = \(variant.ansi.map(Theme.hex).joined(separator: ", "))")
        }
        return lines
    }
}
