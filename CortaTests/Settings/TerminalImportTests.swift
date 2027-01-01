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
import Synchronization
import Testing

@testable import Corta

struct TerminalImportTests {
    @Test func ghosttyPreviewsOnlyStaticSupportedFieldsAndSkipsSensitiveValues() throws {
        let source = try TerminalImport.ghostty("""
        # Selected Ghostty file
        font-family = "Menlo"
        font-size = 15.8
        macos-option-as-alt = left
        cursor-style = bar
        cursor-style-blink = true
        copy-on-select = clipboard
        foreground = #fed
        palette = 2=012345
        command = /do/not/run
        config-file = /do/not/read
        env = MY_PRIVATE_KEY=do-not-copy
        keybind = super+ctrl+y=new_tab
        keybind = super+shift+u=text:do-not-copy
        """)
        let plan = source.preview(in: Configuration())
        #expect(plan.skipped == ["command", "config-file", "env", "keybind"])
        #expect(!plan.displayText.contains("do-not-copy"))
        #expect(!plan.displayText.contains("/do/not/"))
        #expect(plan.conflicts.isEmpty)
        let (config, unknown) = Configuration.parse(plan.changes.joined(separator: "\n"))
        #expect(unknown.isEmpty)
        #expect(config.fontFamily == "Menlo")
        #expect(config.fontSize == 16)
        #expect(config.leftOption == .meta && config.rightOption == .text)
        #expect(config.copyOnSelect && config.cursorBlink)
        #expect(config.cursorShape == .bar)
        #expect(config.keybindings[.newTab] == Shortcut("y", [.control, .command]))
        let theme = try #require(Theme.named(config.theme, in: config))
        #expect(Theme.hex(theme.light.foreground) == "#ffeedd")
        #expect(Theme.hex(theme.dark.ansi[2]) == "#012345")
    }

    @Test func bundledGhosttyThemeLoadsColorsOnlyAndHonorsOverrides() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let theme = folder.appendingPathComponent("Sample Night")
        try """
        palette = 2=#234f75
        foreground = #ffffff
        background = #123456
        font-size = 23
        command = private-command
        copy-on-select = clipboard
        """.write(to: theme, atomically: true, encoding: .utf8)
        let config = "background = #112233\ntheme = Sample Night\nforeground = #dddddd"
        let plan = try TerminalImport.ghostty(config, palettes: folder).preview(in: Configuration())
        #expect(plan.skipped.isEmpty)
        #expect(plan.changes.count == 7)
        #expect(plan.changes.contains("theme.imported-ghostty.dark.ansi2 = #234f75"))
        #expect(plan.changes.contains("theme.imported-ghostty.dark.background = #112233"))
        #expect(plan.changes.contains("theme.imported-ghostty.light.foreground = #dddddd"))
        #expect(!plan.displayText.contains("private-command"))
        let link = folder.appendingPathComponent("Link")
        try files.createSymbolicLink(at: link, withDestinationURL: theme)
        for name in ["Missing", "Link", "../Sample Night", theme.path, "./Sample Night", "dark:A,light:B"] {
            let rejected = try TerminalImport.ghostty("theme = " + name, palettes: folder)
            #expect(rejected.skipped == ["theme"])
            #expect(rejected.colors.isEmpty)
        }
    }

    @Test func ghosttyPrivateSelectionNeverBecomesASystemCopy() throws {
        for mode in ["true", "primary", "none", "false", "clipboard", "both"] {
            let source = try TerminalImport.ghostty("copy-on-select = \(mode)")
            let plan = source.preview(in: Configuration())
            let expected = mode == "clipboard" || mode == "both"
            #expect(plan.changes == ["copy-on-select = \(expected)"])
            #expect(plan.skipped.isEmpty == ["none", "false", "clipboard"].contains(mode))
        }
    }

    @Test func shortcutsRespectExistingOverridesFixedMenusAndTerminalPrefixes() throws {
        let current = Configuration.parse("""
        recall-hotkey = alt+space
        bind.new-tab = ctrl+cmd+y
        sequence.copy = ctrl+cmd+k > c
        """).configuration
        let source = try TerminalImport.ghostty("""
        keybind = super+ctrl+r=new_tab
        keybind = super+w=copy_to_clipboard
        keybind = super+ctrl+k=paste_from_clipboard
        keybind = super+q=new_window
        keybind = ctrl+b=new_split:right
        """)
        let plan = source.preview(in: current) { $0 == Shortcut("q", .command) }
        #expect(plan.changes.isEmpty)
        #expect(plan.conflicts.count == 4)
        #expect(plan.skipped == ["bind.split-right"])
    }

    @Test func importedPaletteKeepsPreviousThemesAndNeverExpandsPaths() throws {
        let current = Configuration.parse("theme.imported-ghostty.name = Mine").configuration
        let source = try TerminalImport.ghostty("""
        background = #192030
        palette = 19=#ffffff
        theme = ~/Downloads/danger
        shell-integration = zsh
        keybind = global:super+q=quit
        font-size = nan
        font-family = /untrusted/file
        """)
        let plan = source.preview(in: current)
        #expect(plan.changes.contains("theme = imported-ghostty-2"))
        #expect(plan.changes.count == 3)
        #expect(plan.skipped.count == 6)
        #expect(!plan.displayText.contains("danger"))
    }

    @Test func iTermProfilesSupportDefaultSelectionAndRejectExecutableBindings() throws {
        let source = Data(#"""
        {
          "Default Bookmark Guid":"two", "CopySelection":false,
          "New Bookmarks":[
            {"Name":"One", "Guid":"one", "Normal Font":"Menlo-Regular 12"},
            {"Name":"Two", "Guid":"two", "Normal Font":"Menlo-Regular 18",
             "Right Option Key Sends":0, "Option Key Sends":2, "Cursor Type":0,
             "Foreground Color":{"Red Component":1, "Green Component":0, "Blue Component":0.5},
             "Command":"never expose this", "Triggers":[{"action":"never expose this"}],
             "Keyboard Map":{"0x79-0x140000":{"Action":18},"0x75-0x100000":{"Action":35,"Text":"never expose this"}}}
          ]
        }
        """#.utf8)
        let profiles = try TerminalImport.parse(source)
        #expect(profiles.count == 2)
        let selected = try #require(profiles.first)
        #expect(selected.label.hasSuffix("Two"))
        let plan = selected.preview(in: Configuration())
        #expect(plan.skipped.count == 3)
        #expect(!plan.displayText.contains("never expose this"))
        #expect(plan.changes.contains("bind.focus-left = ctrl+cmd+y"))
        let (config, unknown) = Configuration.parse(plan.changes.joined(separator: "\n"))
        #expect(unknown.isEmpty)
        #expect(config.fontFamily == "Menlo" && config.fontSize == 18)
        #expect(config.leftOption == .meta && config.rightOption == .text)
        #expect(!config.copyOnSelect)
        #expect(config.cursorShape == .underline)
        #expect(config.customThemes.first.map { Theme.hex($0.dark.foreground) } == "#ff0080")
    }

    @Test func iTermPlistsSupportStaticColorsButNeverInjectConfigLines() throws {
        let input: [String: Any] = [
            "Normal Font": "Menlo\nallow-clipboard-write = true 16", "Option Key Sends": 1,
            "Ansi 3 Color": ["Red Component": 1, "Green Component": 0, "Blue Component": 1],
            "Cursor Color": ["Red Component": 10, "Green Component": 0, "Blue Component": 1],
        ]
        for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: input, format: format, options: 0)
            let profile = try #require(TerminalImport.parse(data).first)
            let plan = profile.preview(in: Configuration())
            #expect(plan.skipped.count == 3)
            #expect(!plan.displayText.contains("allow-clipboard-write"))
            #expect(plan.changes.contains("theme.imported-iterm2.light.ansi3 = #ff00ff"))
            #expect(!plan.changes.contains(where: { $0.contains("\n") }))
        }
    }

    @Test func invalidAndOversizedSourcesAreRejected() {
        for data in [Data(), Data([0xFF, 0xFE]), Data("{".utf8),
                     Data(repeating: 32, count: ConfigurationStore.maximumFileBytes + 1)] {
            #expect(throws: (any Error).self) { try TerminalImport.parse(data) }
        }
    }

    @MainActor
    @Test func loadRejectsUnreadableDirectoryNonFileAndOversizedURLs() throws {
        let dir = try makeTempDirectory()
        defer {
            let locked = dir.appendingPathComponent("locked.conf")
            chmod(locked.path, 0o600)
            try? FileManager.default.removeItem(at: dir)
        }

        let web = try #require(URL(string: "https://example.com/ghostty"))
        #expect(throws: TerminalImport.InvalidSource.self) { try TerminalImport.load(web) }
        #expect(throws: TerminalImport.InvalidSource.self) { try TerminalImport.load(dir) }

        let locked = dir.appendingPathComponent("locked.conf")
        try Data("font-size = 15\n".utf8).write(to: locked)
        try #require(chmod(locked.path, 0o000) == 0)
        #expect(throws: TerminalImport.InvalidSource.self) { try TerminalImport.load(locked) }

        let huge = dir.appendingPathComponent("huge.conf")
        try Data(repeating: 0x20, count: ConfigurationStore.maximumFileBytes + 1).write(to: huge)
        #expect(throws: TerminalImport.InvalidSource.self) { try TerminalImport.load(huge) }
    }

    @MainActor
    @Test func ghosttyPreviewListsAllThreeBucketsAndPreservesCustomThemesOnApply() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try """
        theme.mine.name = Mine
        theme.mine.dark.background = #010203
        bind.new-tab = ctrl+cmd+y
        recall-hotkey = alt+space
        """.write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let source = try TerminalImport.ghostty("""
        font-size = 16
        background = #102030
        keybind = super+ctrl+r=new_tab
        keybind = super+q=new_window
        command = /bin/secret-cmd
        env = TOKEN=top-secret
        """)
        let plan = source.preview(in: snapshot.configuration) { $0 == Shortcut("q", .command) }
        #expect(!plan.changes.isEmpty && plan.conflicts.count == 2 && plan.skipped == ["command", "env"])
        #expect(plan.displayText.contains("\(L10n.text("migration.supported")) (\(plan.changes.count))"))
        #expect(plan.displayText.contains("\(L10n.text("migration.conflicts")) (2)"))
        #expect(plan.displayText.contains("\(L10n.text("migration.skipped")) (2)"))
        #expect(!plan.displayText.contains("secret"))

        #expect(importer.apply(plan, to: snapshot))
        #expect(store.configuration.fontSize == 16)
        #expect(Theme.named("mine", in: store.configuration) != nil)
        #expect(Theme.named(store.configuration.theme, in: store.configuration) != nil)
    }

    @MainActor
    @Test func iTermMultiProfileSwitchAppliesOnlyChosenNonDefaultProfile() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)

        let data = Data(#"""
        {
          "Default Bookmark Guid":"one", "CopySelection":true,
          "New Bookmarks":[
            {"Name":"DefaultOne", "Guid":"one", "Normal Font":"Menlo-Regular 12", "Cursor Type":2},
            {"Name":"SecondProfile", "Guid":"two", "Normal Font":"Menlo-Regular 18", "Cursor Type":1}
          ]
        }
        """#.utf8)
        let profiles = try TerminalImport.parse(data)
        try #require(profiles.count == 2)
        #expect(profiles[0].label.hasSuffix("DefaultOne"))
        #expect(profiles[1].label.hasSuffix("SecondProfile"))

        let snapshot = try #require(store.snapshotForImport())
        let plan = profiles[1].preview(in: snapshot.configuration)
        let (expected, unknown) = Configuration.parse(plan.changes.joined(separator: "\n"))
        #expect(unknown.isEmpty)
        #expect(importer.apply(plan, to: snapshot))
        #expect(store.configuration.fontFamily == expected.fontFamily)
        #expect(store.configuration.fontSize == 18)
        #expect(store.configuration.cursorShape == .bar)
        #expect(store.configuration.copyOnSelect)
    }
}

extension ConfigurationStoreTests {
    @Test func migrationKeepsOriginalBytesAndUndoRefusesSubsequentChanges() throws {
        defer { removeDirectory() }
        let original = "# hand-edited e\u{301}\nfuture-key = untouched\nfont-size = 12"
        try writeFile(original)
        let store = ConfigurationStore(fileURL: file)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        #expect(try Data(contentsOf: file) == Data(original.utf8))
        #expect(importer.apply(plan, to: snapshot))
        #expect(store.configuration.fontSize == 16)
        #expect(importer.canUndo)
        #expect(importer.undo())
        #expect(!importer.canUndo)
        #expect(store.configuration.fontSize == 12)
        #expect(try Data(contentsOf: file) == Data(original.utf8))
        #expect(importer.apply(plan, to: snapshot))
        try writeFile("font-size = 18")
        #expect(!importer.undo())
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 18")
    }

    @Test func migrationRechecksTheOriginalWhenTheReplacementIsReady() throws {
        defer { removeDirectory() }
        let original = "font-size = 12"
        try writeFile(original)
        let store = ConfigurationStore(fileURL: file) { url in
            // Simulate an editor saving while the imported file was staged.
            let dir = url.deletingLastPathComponent()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if names.contains(where: { $0.hasPrefix(".config.") }) { return .text("font-size = 17") }
            return UserFile.readText(at: url)
        }
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        #expect(importer.applyResult(plan, to: snapshot) == .stale)
        #expect(!importer.canUndo)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test func migrationRejectsStalePreviewIncludingNormalizationOnlyEdits() throws {
        defer { removeDirectory() }
        try writeFile("# é\nfont-size = 13")
        let store = ConfigurationStore(fileURL: file)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 15").preview(in: snapshot.configuration)
        let edited = "# e\u{301}\nfont-size = 13"
        try writeFile(edited)
        #expect(importer.applyResult(plan, to: snapshot) == .stale)
        #expect(!importer.canUndo)
        #expect(try Data(contentsOf: file) == Data(edited.utf8))
    }

    @Test func importReceiptsDoNotReplayWrites() throws {
        defer { removeDirectory() }
        try writeFile("font-size = 12")
        let calls = Mutex(0)
        let store = ConfigurationStore(
            fileURL: file,
            writeFile: { text, url, limit, exclusive, commit in
                let attempt = calls.withLock { $0 += 1; return $0 }
                if attempt == 1 { throw POSIXError(.EACCES) }
                try UserFile.write(text, to: url, maximumBytes: limit,
                                   exclusiveCreate: exclusive, shouldCommit: commit)
            },
            retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        let empty = try TerminalImport.ghostty("command = ignored").preview(in: snapshot.configuration)
        #expect(importer.applyResult(empty, to: snapshot) == nil)
        #expect(calls.withLock { $0 } == 0)
        let failure = importer.applyResult(plan, to: snapshot)
        let reason = try #require(store.lastWriteError?.localizedDescription)
        #expect(failure == .writeFailed(reason))
        #expect(!importer.canUndo && calls.withLock { $0 } == 1)
        #expect(importer.applyResult(plan, to: snapshot) == .replaced)
        #expect(importer.canUndo && calls.withLock { $0 } == 2)
        #expect(!TerminalSettingsMigration(store: store).canUndo)
        #expect(importer.undoResult() == .restored)
        #expect(importer.undoResult() == .unavailable)
        #expect(calls.withLock { $0 } == 3)
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 12")
    }
}

extension ConfigurationStoreTests {
    @Test func ordinaryUndoDoesNotReviveAnExpiredImportBackup() throws {
        defer { removeDirectory() }
        try writeFile("font-size = 12\nfuture = keep")
        let store = ConfigurationStore(fileURL: file)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        try #require(importer.apply(plan, to: snapshot))
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        #expect(store.update(undoManager: undo) { $0.fontSize = 20 })
        undo.endUndoGrouping()
        #expect(!importer.canUndo)
        undo.undo()
        #expect(store.configuration.fontSize == 16)
        #expect(!importer.undo())
        undo.redo()
        #expect(store.configuration.fontSize == 20)
        let external = Data("font-size = 21\nfuture = keep".utf8)
        try external.write(to: file, options: .atomic)
        undo.undo()
        #expect(store.lastWriteError != nil)
        #expect(try Data(contentsOf: file) == external)
        #expect(!importer.canUndo)
    }
}
