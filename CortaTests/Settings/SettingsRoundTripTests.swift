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
