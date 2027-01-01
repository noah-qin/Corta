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
import Foundation
import Testing

@testable import Corta

@MainActor
struct SettingsRoundTripTests {
    @Test func presetEditorKeepsEachVariableOnItsOwnLine() throws {
        let preset = try #require(Preset.edited(
            name: "demo", shell: "/bin/sh", directory: "/tmp", arguments: " -l   -i ",
            environment: "FIRST=a=b\r\nSECOND=#123\r\nEMPTY="))
        #expect(preset.environment == ["FIRST": "a=b", "SECOND": "#123", "EMPTY": ""])
        #expect(preset.arguments == ["-l", "-i"])
        let text = preset.serializedLines.joined(separator: "\r\n")
        #expect(Configuration.parse(text).configuration.presets == [preset])
    }

    @Test func presetEditorRefusesLossyInputs() {
        for input in ["A=1\nA=2", "A= 1", "A=1 ", "A=a#b", "BAD KEY=x", "=x", "A=x\0"] {
            #expect(Preset.edited(
                name: "demo", shell: "/bin/sh", directory: "", arguments: "", environment: input) == nil)
        }
        for input in ["\"two words\"", "'two words'", "a\tb", "one#two", "a\nb"] {
            #expect(Preset.edited(
                name: "demo", shell: "/bin/sh", directory: "", arguments: input, environment: "") == nil)
        }
    }

    @Test func directPresetSavesRejectLossyArgumentAndKeyBoundaries() {
        var preset = Preset(name: "demo")
        for arguments in [["two words"], ["one", "", "two"], ["a\tb"]] {
            preset.arguments = arguments
            #expect(!preset.hasRepresentableValues)
        }
        preset.arguments = ["-l", "-i"]
        for key in ["", "BAD=KEY", "VAR ", "BAD\nKEY", "A\0B"] {
            preset.environment = [key: "value"]
            #expect(!preset.hasRepresentableValues)
        }
        preset.environment = ["FIRST": "a=b", "OTHER": "#abc"]
        #expect(preset.hasRepresentableValues)
        let text = preset.serializedLines.joined(separator: "\n")
        #expect(Configuration.parse(text).configuration.presets == [preset])
    }

    @Test func symbolBindingsSurviveConfigComments() throws {
        for key in ["#", "+", "=", ",", ";", "/"] {
            var configuration = Configuration()
            let shortcut = Shortcut(key, [.command, .shift])
            configuration.keybindings[.newTab] = shortcut
            let line = "bind.new-tab = \(shortcut.text) # trailing comment"
            let parsed = Configuration.parse(line).configuration
            #expect(parsed.keybindings[.newTab] == shortcut)
            #expect(Configuration.parse(configuration.serialized()).configuration == configuration)
            #expect(shortcut.displayText == "⇧⌘" + key)
        }
        let sequence = try #require(ShortcutSequence("cmd+y > hash"))
        #expect(sequence.suffix.key == "#")
        #expect(ShortcutSequence(sequence.text) == sequence)
    }

    @Test func largeThresholdSurvivesSerializationAndConflictComparison() {
        for value in [30.0, 1.5, 1e20, Double.greatestFiniteMagnitude] {
            let parsed = Configuration.parse("notification-threshold = \(value)").configuration
            #expect(parsed.notificationThreshold == value)
            let restored = Configuration.parse(parsed.serialized()).configuration
            #expect(restored == parsed)
            #expect(restored.fieldMap() == parsed.fieldMap())
        }
        #expect(ConfigurationKey.number(30) == "30")
    }

    @Test func inlineCommentsCannotTruncateEditorValues() {
        #expect(Configuration.normalizedAgentProcesses("tool#local") == nil)
        #expect(!Configuration.isUsableOpenFileCommand("/tmp/tool#local {file}"))
        #expect(Configuration.isUsableOpenFileCommand("/tmp/tool {file}"))
    }

    @Test func malformedColorsDoNotMoveOtherSlots() throws {
        for value in ["#+1ff00", "ff-000", "#ff00+1"] {
            #expect(Theme.color(value) == nil)
        }
        let text = """
            theme.demo.inherit = mono
            theme.demo.dark.ansi = #123, invalid, #789
            theme.demo.dark.ansi16 = #aaa
            theme.demo.light.ansi = #123, #789
            """
        let (config, unknown) = Configuration.parse(text)
        let theme = try #require(config.customThemes.first)
        #expect(theme.dark.ansi == Theme.mono.dark.ansi)
        #expect(theme.light.ansi[1] == Theme.color("#789"))
        #expect(unknown.map(\.0) == ["theme.demo.dark.ansi", "theme.demo.dark.ansi16"])
        #expect(Configuration.parse(config.serialized(preserving: unknown)).configuration == config)
    }

    @Test func themeEditChecksDiskBeforeWatcherDelivery() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("theme.demo.name = First\n".utf8).write(to: url)
        let store = ConfigurationStore(fileURL: url)
        let source = try #require(store.configuration.customThemes.first)
        let editor = ThemeEditorModel(source: source, editing: true)
        editor.displayName = "Local"
        let external = Data("theme.demo.name = External\nfuture = keep\n".utf8)
        try external.write(to: url, options: .atomic)
        #expect(!editor.save(to: store))
        #expect(editor.error == L10n.text("theme.conflict"))
        #expect(try Data(contentsOf: url) == external)
        #expect(store.configuration.customThemes.first?.displayName == "External")
    }

    @Test func secondImportRestoresFirstImportBytesOnlyOnce() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = "# e\u{301}\r\nfont-size = 12\r\nfuture = keep\r\n"
        try Data(original.utf8).write(to: url)
        let store = ConfigurationStore(fileURL: url)
        #expect(store.configuration.fontSize == 12)
        #expect(store.unknownKeys.first?.0 == "future")
        let migration = TerminalSettingsMigration(store: store)
        let first = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 17").preview(in: first.configuration)
        try #require(migration.apply(plan, to: first))
        let bytes = try Data(contentsOf: url)
        let second = try #require(store.snapshotForImport())
        let next = try TerminalImport.ghostty("font-size = 20").preview(in: second.configuration)
        try #require(migration.apply(next, to: second))
        #expect(store.configuration.fontSize == 20)
        #expect(migration.undo())
        #expect(store.configuration.fontSize == 17)
        #expect(!migration.undo())
        #expect(try Data(contentsOf: url) == bytes)
    }
}

@MainActor
extension SettingsRoundTripTests {
    struct BoolSettingCase: Sendable, CustomTestStringConvertible {
        let key: String
        let path: WritableKeyPath<Configuration, Bool> & Sendable
        let defaultValue: Bool
        var testDescription: String { key }
    }

    nonisolated private static let boolSettingCases: [BoolSettingCase] = [
        .init(key: "restore-windows", path: \.restoreWindows, defaultValue: true),
        .init(key: "restore-ssh-destinations", path: \.restoreSSHDestinations, defaultValue: false),
        .init(key: "confirm-close", path: \.confirmClose, defaultValue: true),
        .init(key: "notify-on-long-task", path: \.notifyOnLongTask, defaultValue: false),
        .init(key: "notify-from-programs", path: \.notifyFromPrograms, defaultValue: false),
        .init(key: "agent-status", path: \.agentStatus, defaultValue: true),
        .init(key: "update-auto-check", path: \.updateAutoCheck, defaultValue: true),
        .init(key: "suggest-applications-folder", path: \.suggestApplicationsFolder, defaultValue: true),
        .init(key: "cursor-blink", path: \.cursorBlink, defaultValue: false),
        .init(key: "status-bar", path: \.statusBar, defaultValue: false),
        .init(key: "copy-on-select", path: \.copyOnSelect, defaultValue: true),
        .init(key: "focus-follows-mouse", path: \.focusFollowsMouse, defaultValue: false),
        .init(key: "allow-clipboard-write", path: \.allowClipboardWrite, defaultValue: false),
        .init(key: "secure-keyboard-entry", path: \.secureKeyboardEntry, defaultValue: false),
        .init(key: "copy-on-select-local-only", path: \.copyOnSelectLocalOnly, defaultValue: true),
    ]

    @Test("boolean settings toggle, persist, reload independently, and restore without clobbering neighbors",
          arguments: boolSettingCases)
    func booleanSettingsTogglePersistReloadAndRestore(_ entry: BoolSettingCase) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try "rows = 42\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        #expect(model.configuration[keyPath: entry.path] == entry.defaultValue)

        let toggled = !entry.defaultValue
        model.set(entry.path, toggled)
        await model.waitForPendingEdits()
        let reopened = ConfigurationStore(fileURL: file, retryDelay: 60)
        #expect(reopened.readError == nil)
        #expect(reopened.configuration[keyPath: entry.path] == toggled)
        #expect(reopened.configuration.rows == 42)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("\(entry.key) = \(toggled)"))

        model.set(entry.path, entry.defaultValue)
        await model.waitForPendingEdits()
        #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration[keyPath: entry.path]
            == entry.defaultValue)
    }

    struct ChoiceSettingCase: Sendable, CustomTestStringConvertible {
        let key: String
        let defaultRaw: String
        let legalRaws: [String]
        let apply: @MainActor @Sendable (SettingsModel, String) -> Void
        let read: @Sendable (Configuration) -> String
        var testDescription: String { key }
    }

    nonisolated private static func choiceCase<Value: RawRepresentable & CaseIterable & Sendable>(
        _ key: String, _ path: WritableKeyPath<Configuration, Value> & Sendable, defaultValue: Value
    ) -> ChoiceSettingCase where Value.RawValue == String {
        ChoiceSettingCase(
            key: key, defaultRaw: defaultValue.rawValue, legalRaws: Value.allCases.map(\.rawValue),
            apply: { model, raw in if let value = Value(rawValue: raw) { model.set(path, value) } },
            read: { $0[keyPath: path].rawValue })
    }

    nonisolated private static let choiceSettingCases: [ChoiceSettingCase] = [
        choiceCase("appearance", \.appearance, defaultValue: .auto),
        choiceCase("emoji-rendering", \.emojiRendering, defaultValue: .color),
        choiceCase("cursor-shape", \.cursorShape, defaultValue: .block),
        choiceCase("bell", \.bell, defaultValue: .visual),
        choiceCase("input-source-indicator", \.inputSourceIndicator, defaultValue: .auto),
        choiceCase("input-source-indicator-position", \.inputSourceIndicatorPosition, defaultValue: .toolbar),
        choiceCase("left-option", \.leftOption, defaultValue: .inherit),
        choiceCase("right-option", \.rightOption, defaultValue: .inherit),
        choiceCase("paste-warning", \.pasteWarning, defaultValue: .dangerous),
        choiceCase("link-activation", \.linkActivation, defaultValue: .command),
        choiceCase("mouse-override-modifier", \.mouseOverrideModifier, defaultValue: .option),
    ]

    @Test("choice settings persist every legal value through SettingsModel and restore defaults",
          arguments: choiceSettingCases)
    func choiceSettingsRoundTripAllCases(_ entry: ChoiceSettingCase) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        #expect(entry.read(model.configuration) == entry.defaultRaw)

        // Setting the initial default is a no-op and need not create a config file.
        // Start with a real change so every subsequent read checks persisted bytes.
        let firstChange = try #require(entry.legalRaws.first { $0 != entry.defaultRaw })
        for raw in [firstChange] + entry.legalRaws + [entry.defaultRaw] {
            entry.apply(model, raw)
            await model.waitForPendingEdits()
            let reloaded = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
            #expect(entry.read(reloaded) == raw, "\(entry.key) -> \(raw)")
            #expect(try String(contentsOf: file, encoding: .utf8).contains("\(entry.key) = \(raw)"))
        }
        if entry.key == "paste-warning" {
            var config = Configuration()
            config.pasteWarning = .always
            config.warnsOnPaste = true
            #expect(config.pasteWarning == .always)
            config.warnsOnPaste = false
            #expect(config.pasteWarning == .off)
            config.warnsOnPaste = true
            #expect(config.pasteWarning == .dangerous)
        }
    }

    @Test("notification-threshold and command-history-limit clamp bounds and refuse invalid drafts",
          arguments: [true, false])
    func thresholdAndHistoryLimitBoundaries(_ testThreshold: Bool) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let model = SettingsModel(store: ConfigurationStore(fileURL: file, retryDelay: 60))

        if testThreshold {
            let field = SettingsNumberField(threshold: model)
            for invalid in ["", "abc", "12ms"] {
                field.submit(invalid, original: 30)
                await model.waitForPendingEdits()
                #expect(model.notificationThreshold == 30)
                #expect(model.saveStatus.kind == .adjusted)
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
            for (input, expected, adjusted) in [
                (0.0, 1.0, true), (0.5, 1.0, true), (1.0, 1.0, false),
                (1.5, 1.5, false), (86_400.0, 86_400.0, false), (86_401.0, 86_400.0, true),
            ] {
                model.setNotificationThreshold(input)
                await model.waitForPendingEdits()
                #expect(model.notificationThreshold == expected)
                #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.notificationThreshold
                    == expected)
                #expect(model.saveStatus.kind == (adjusted ? .adjusted : .saved))
            }
        } else {
            let field = SettingsNumberField(
                model, label: "ui.history.commands", width: 64, range: Configuration.commandHistoryLimitRange,
                value: \.commandHistoryLimit, set: model.setCommandHistoryLimit)
            for invalid in ["", "abc", 5.5.formatted()] {
                field.submit(invalid, original: 512)
                await model.waitForPendingEdits()
                #expect(model.commandHistoryLimit == 512)
                #expect(model.saveStatus.kind == .adjusted)
                #expect(model.saveStatus.message.contains("\(0.formatted())–\(10_000.formatted())"))
                #expect(!FileManager.default.fileExists(atPath: file.path))
            }
            for (input, expected, adjusted) in [
                (-1, 0, true), (0, 0, false), (1, 1, false), (10_000, 10_000, false), (10_001, 10_000, true),
            ] {
                model.setCommandHistoryLimit(input)
                await model.waitForPendingEdits()
                #expect(model.commandHistoryLimit == expected)
                #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.commandHistoryLimit
                    == expected)
                #expect(model.saveStatus.kind == (adjusted ? .adjusted : .saved))
            }
        }
    }

    @Test("status items, network interface 31/32 bounds, and direct/IME color fields round-trip",
          arguments: [true, false])
    func statusItemsNetworkInterfaceAndInputSourceColors(_ direct: Bool) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let model = SettingsModel(store: ConfigurationStore(fileURL: file, retryDelay: 60))

        // ST45 / ST46: direct vs IME color canonicalization, clearing, and side isolation.
        model.setInputSourceColor("#f00", direct: direct)
        await model.waitForPendingEdits()
        let first = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        #expect((direct ? first.inputSourceDirectColor : first.inputSourceIMEColor) == "#ff0000")
        #expect((direct ? first.inputSourceIMEColor : first.inputSourceDirectColor).isEmpty)

        model.setInputSourceColor("not-a-color", direct: direct)
        await model.waitForPendingEdits()
        #expect(model.saveStatus.kind == .adjusted)
        #expect(model.saveStatus.message == L10n.text("inputSource.color.invalid"))
        #expect((direct ? model.inputSourceDirectColor : model.inputSourceIMEColor) == "#ff0000")

        model.setInputSourceColor("", direct: direct)
        await model.waitForPendingEdits()
        let cleared = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        #expect((direct ? cleared.inputSourceDirectColor : cleared.inputSourceIMEColor).isEmpty)

        // ST28 / ST29: status-items empty set + single item; network interface 31 vs 32 char boundary.
        if direct {
            for item in SystemMetrics.Item.allCases { model.setStatusItem(item, enabled: false) }
            await model.waitForPendingEdits()
            #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.statusItems.isEmpty)
            model.setStatusItem(.network, enabled: true)
            await model.waitForPendingEdits()
            #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.statusItems == [.network])

            let maxValid = String(repeating: "a", count: 31)
            model.setStatusNetworkInterface(" \(maxValid) ")
            await model.waitForPendingEdits()
            #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.statusNetworkInterface
                == maxValid)
            for rejected in ["", "en 0", "en/0", String(repeating: "a", count: 32), "网卡"] {
                model.setStatusNetworkInterface(rejected)
                await model.waitForPendingEdits()
                #expect(model.statusNetworkInterface == maxValid, "\(rejected) must not overwrite valid interface")
            }
        }
    }

    struct OptionMatrixCase: Sendable, CustomTestStringConvertible {
        let optionAsMeta: Bool
        let left: Configuration.OptionBehavior
        let right: Configuration.OptionBehavior
        let expectLeftMeta: Bool
        let expectRightMeta: Bool
        var testDescription: String { "legacy=\(optionAsMeta),left=\(left.rawValue),right=\(right.rawValue)" }
    }

    nonisolated private static let optionMatrixCases: [OptionMatrixCase] = [
        .init(optionAsMeta: false, left: .inherit, right: .inherit, expectLeftMeta: false, expectRightMeta: false),
        .init(optionAsMeta: true, left: .inherit, right: .inherit, expectLeftMeta: true, expectRightMeta: true),
        .init(optionAsMeta: false, left: .meta, right: .text, expectLeftMeta: true, expectRightMeta: false),
        .init(optionAsMeta: false, left: .text, right: .meta, expectLeftMeta: false, expectRightMeta: true),
        .init(optionAsMeta: true, left: .text, right: .inherit, expectLeftMeta: false, expectRightMeta: true),
        .init(optionAsMeta: true, left: .inherit, right: .text, expectLeftMeta: true, expectRightMeta: false),
    ]

    @Test("left/right Option overrides and legacy option-as-meta resolve per side and round-trip",
          arguments: optionMatrixCases)
    func optionAsMetaMatrixResolvesPerSide(_ entry: OptionMatrixCase) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let model = SettingsModel(store: ConfigurationStore(fileURL: file, retryDelay: 60))
        model.set(\.optionAsMeta, entry.optionAsMeta)
        model.set(\.leftOption, entry.left)
        model.set(\.rightOption, entry.right)
        await model.waitForPendingEdits()
        let config = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        let leftFlag: NSEvent.ModifierFlags = [.option, .init(rawValue: 0x20)]
        let rightFlag: NSEvent.ModifierFlags = [.option, .init(rawValue: 0x40)]
        #expect(config.sendsMeta(leftFlag) == entry.expectLeftMeta)
        #expect(config.sendsMeta(rightFlag) == entry.expectRightMeta)
    }

    @Test("iTerm2 profile import honors 0/1/64/65 profile limits, duplicate names, and pure palettes",
          arguments: [0, 1, 64, 65])
    func iTermImportProfileCountBoundaries(_ count: Int) throws {
        let bookmarks: [[String: Any]] = (0..<count).map { index in
            ["Name": "Shared", "Guid": "guid-\(index)", "Normal Font": "Menlo-Regular \(12 + (index % 5))"]
        }
        let payload: [String: Any] = [
            "Default Bookmark Guid": "guid-\(max(0, count - 1))",
            "New Bookmarks": bookmarks,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        if count == 0 || count == 65 {
            #expect(throws: TerminalImport.InvalidSource.self) { try TerminalImport.parse(data) }
        } else {
            let profiles = try TerminalImport.parse(data)
            #expect(profiles.count == count)
            #expect(profiles.allSatisfy { $0.label == "iTerm2 · Shared" })
            let promoted = try #require(profiles.first).preview(in: Configuration())
            #expect(promoted.changes.contains("font-size = \(12 + ((count - 1) % 5))"))
        }
        if count == 1 {
            let palette: [String: Any] = [
                "Background Color": ["Red Component": 0.0, "Green Component": 0.5, "Blue Component": 1.0],
                "Ansi 0 Color": ["Red Component": 0.0, "Green Component": 0.0, "Blue Component": 0.0],
            ]
            let plist = try PropertyListSerialization.data(fromPropertyList: palette, format: .xml, options: 0)
            let pure = try #require(TerminalImport.parse(plist).first)
            let plan = pure.preview(in: Configuration())
            #expect(plan.skipped.isEmpty)
            #expect(plan.changes.contains("theme.imported-iterm2.dark.background = #0080ff"))
            #expect(plan.changes.contains("theme.imported-iterm2.light.ansi0 = #000000"))
        }
    }
}
