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

/// Upgrade and reliability regressions for legacy keybindings (UPG-01),
/// import undo state & validation (UX25), and clipboard preference continuity (SEC-08).
@MainActor
struct PreferencesUpgradeTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-prefs-upg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - UPG-01: Legacy keybindings vs V2 defaults

    @Test("legacy explicit bindings claiming V2 default keys win without silent theft")
    func legacyOverrideWinsOverV2Defaults() throws {
        struct OverrideCase {
            let legacy: TerminalCommand
            let spec: String
            let v2Command: TerminalCommand
        }
        let cases: [OverrideCase] = [
            .init(legacy: .splitRight, spec: "shift+cmd+n", v2Command: .newPrivateWindow),
            .init(legacy: .splitDown, spec: "shift+cmd+j", v2Command: .quickJump),
            .init(legacy: .splitRight, spec: "shift+cmd+w", v2Command: .closeWindow),
            .init(legacy: .find, spec: "alt+cmd+p", v2Command: .switchWorkspace),
            .init(legacy: .copy, spec: "alt+cmd+b", v2Command: .previousWorkspace),
        ]
        for entry in cases {
            let text = "\(entry.legacy.configurationKey) = \(entry.spec)\n"
            let (config, unknown) = Configuration.parse(text)
            #expect(unknown.isEmpty)
            let expected = try #require(Shortcut.parse(entry.spec))
            #expect(config.keybindings[entry.legacy] == expected)
            #expect(
                config.keybindings[entry.v2Command] == nil,
                "\(entry.v2Command) must yield to explicit \(entry.legacy)")

            let serialized = config.serialized(preserving: unknown)
            let (reloaded, _) = Configuration.parse(serialized)
            #expect(reloaded.keybindings[entry.legacy] == expected)
            #expect(reloaded.keybindings[entry.v2Command] == nil)
        }
    }

    @Test("sequence prefix matching a V2 default suppresses that V2 default")
    func sequencePrefixSuppressesV2Default() throws {
        let (config, unknown) = Configuration.parse("sequence.split-down = shift+cmd+j > d\n")
        #expect(unknown.isEmpty)
        #expect(config.keybindings[.quickJump] == nil)
        var state = ShortcutSequence.State()
        let prefix = try #require(Shortcut.parse("shift+cmd+j"))
        let suffix = try #require(Shortcut.parse("d"))
        #expect(state.advance(prefix, at: 1, bindings: config.keybindings) == .waiting)
        #expect(state.advance(suffix, at: 1.1, bindings: config.keybindings) == .run(.splitDown))
    }

    @Test("malformed bind line is preserved in unknown instead of injecting default override")
    func malformedBindPreservedInUnknown() {
        let (config, unknown) = Configuration.parse("bind.split-right = not-a-key\n")
        #expect(unknown.count == 1)
        #expect(unknown.first?.0 == "bind.split-right")
        #expect(unknown.first?.1 == "not-a-key")
        #expect(!config.keybindings.overriddenCommands.contains { $0.0 == .splitRight })
    }

    @Test("resetShortcut refuses to create a conflict with another command")
    func resetShortcutRefusesConflict() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "bind.split-right = \nbind.split-down = cmd+d\n".write(
            to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file)
        let model = SettingsModel(store: store)
        model.resetShortcut(.splitRight)
        #expect(store.configuration.keybindings[.splitRight] == nil)
        #expect(model.saveStatus.kind == .adjusted)
    }

    // MARK: - UX25: Undo after importing settings

    @Test("validateMenuItem disables undoTerminalImport when no import can be undone")
    func validateMenuItemDisablesUndoInitially() {
        let item = NSMenuItem(
            title: TerminalCommand.undoTerminalImport.title,
            action: #selector(AppDelegate.undoTerminalImport(_:)),
            keyEquivalent: "")
        let delegate = AppDelegate()
        let enabled = delegate.validateMenuItem(item)
        #expect(enabled == TerminalSettingsMigration.shared.canUndo)
    }

    @Test("built-in edit and external comment-only edit invalidate import undo")
    func editsAfterImportInvalidateUndo() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let original = "font-size = 12\n"
        try original.write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        #expect(importer.apply(plan, to: snapshot))
        #expect(importer.canUndo)

        // Built-in edit must invalidate undo immediately.
        #expect(store.update { $0.bell = .audible })
        #expect(!importer.canUndo)

        // Second import, then reload identical bytes keeps undo enabled.
        let snap2 = try #require(store.snapshotForImport())
        let plan2 = try TerminalImport.ghostty("font-size = 18").preview(in: snap2.configuration)
        #expect(importer.apply(plan2, to: snap2))
        store.reload()
        #expect(importer.canUndo)

        // Comment-only external edit must invalidate undo even though Configuration is equal.
        let disk = try String(contentsOf: file, encoding: .utf8)
        try (disk + "# external comment\n").write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        #expect(!importer.canUndo)
    }

    @Test("stale external edit during undo does not pollute lastWriteError with ECANCELED")
    func staleUndoDoesNotPolluteLastWriteError() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "font-size = 12\n".write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        #expect(importer.apply(plan, to: snapshot))

        // External edit before watcher delivers it.
        try "font-size = 20\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(!importer.undo())
        #expect(!importer.canUndo)
        #expect(store.lastWriteError == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 20\n")
    }

    @Test("write-back failure during undo preserves backup so retry succeeds")
    func writeFailureDuringUndoPreservesBackupForRetry() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let original = "font-size = 12\n"
        try original.write(to: file, atomically: true, encoding: .utf8)

        let failWrite = Mutex(false)
        let store = ConfigurationStore(
            fileURL: file,
            writeFile: { text, url, maxBytes, exclusive, shouldCommit in
                if failWrite.withLock({ $0 }) {
                    throw POSIXError(.EACCES)
                }
                try UserFile.write(
                    text, to: url, maximumBytes: maxBytes,
                    exclusiveCreate: exclusive, shouldCommit: shouldCommit)
            },
            retryDelay: 60)
        let importer = TerminalSettingsMigration(store: store)
        let snapshot = try #require(store.snapshotForImport())
        let plan = try TerminalImport.ghostty("font-size = 16").preview(in: snapshot.configuration)
        #expect(importer.apply(plan, to: snapshot))

        let imported = try Data(contentsOf: file)
        try #require(imported != Data(original.utf8))
        failWrite.withLock { $0 = true }
        if case .writeFailed = importer.undoResult() {
            // Expected
        } else {
            Issue.record("expected .writeFailed when write fails")
        }
        #expect(importer.canUndo, "backup must be kept so user can retry Undo")

        #expect(try Data(contentsOf: file) == imported)
        #expect(store.configuration.fontSize == 16)
        failWrite.withLock { $0 = false }
        #expect(importer.undoResult() == .restored)
        #expect(store.configuration.fontSize == 12)
        #expect(store.lastWriteError == nil)
        #expect(!importer.canUndo)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    // MARK: - SEC-08: Clipboard preference continuity (v1.9.2 -> V2)

    @Test("v1.9.2 generated config preserves explicit copy-on-select-local-only = false and allow-clipboard-write")
    func legacyClipboardPreferencesArePreserved() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        // Representative v1.9.2 generated config fragment (no heuristic reset allowed).
        let legacy = """
            # Corta configuration.
            #
            # This file is the single source of truth.
            copy-on-select = true
            copy-on-select-local-only = false
            allow-clipboard-write = false
            bell = visual
            """ + "\n"
        try legacy.write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        #expect(!store.configuration.copyOnSelectLocalOnly)
        #expect(!store.configuration.allowClipboardWrite)

        // Unrelated edit and reload must preserve explicit false.
        #expect(store.update { $0.bell = .muted })
        let reloaded = ConfigurationStore(fileURL: file, retryDelay: 60)
        #expect(!reloaded.configuration.copyOnSelectLocalOnly)
        #expect(!reloaded.configuration.allowClipboardWrite)

        // Missing key and fresh install default safely to local-only = true, clipboard write = false.
        let (minimal, _) = Configuration.parse("font-size = 14\n")
        #expect(minimal.copyOnSelectLocalOnly)
        #expect(!minimal.allowClipboardWrite)

        let fresh = ConfigurationStore(fileURL: dir.appendingPathComponent("fresh"))
        #expect(fresh.configuration.copyOnSelectLocalOnly)
        let explicit = dir.appendingPathComponent("enabled")
        try "copy-on-select-local-only = true\n".write(to: explicit, atomically: true, encoding: .utf8)
        let enabled = ConfigurationStore(fileURL: explicit)
        #expect(enabled.update { $0.bell = .muted })
        #expect(ConfigurationStore(fileURL: explicit).configuration.copyOnSelectLocalOnly)
    }
}
