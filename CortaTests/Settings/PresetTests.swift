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

/// Named shell/directory/environment presets, as config-file data.
struct PresetTests {
    @Test @MainActor func shellAccessCanBeCorrectedWithoutLaunchingAnything() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var preset = Preset(name: "local")
        #expect(await preset.shellAccessError() == nil)
        preset.shell = directory.path
        #expect(await preset.shellAccessError()?.code == .EACCES)
        let file = directory.appendingPathComponent("shell with spaces")
        preset.shell = file.path
        #expect(await preset.shellAccessError()?.code == .ENOENT)
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(await preset.shellAccessError()?.code == .EACCES)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        #expect(await preset.shellAccessError() == nil)
    }

    @Test("a preset's three parts all parse")
    func fullPreset() throws {
        let (parsed, unknown) = Configuration.parse(
            """
            preset.api.shell = /bin/bash
            preset.api.arguments = -l -i
            preset.api.directory = /tmp
            preset.api.env.API_ENV = staging
            preset.api.env.NO_COLOR = 1
            """)
        #expect(unknown.isEmpty)
        let preset = try #require(parsed.presets.first)
        #expect(preset.name == "api")
        #expect(preset.shell == "/bin/bash")
        #expect(preset.arguments == ["-l", "-i"])
        #expect(preset.directory == "/tmp")
        #expect(preset.environment == ["API_ENV": "staging", "NO_COLOR": "1"])
    }

    /// A preset that only sets a directory is a legal preset — requiring all
    /// three fields would mean nobody writes one.
    @Test("a partial preset inherits the rest")
    func partialPreset() throws {
        let (parsed, _) = Configuration.parse("preset.notes.directory = /tmp")
        let preset = try #require(parsed.presets.first)
        #expect(preset.shell == nil)
        #expect(preset.arguments.isEmpty)
        #expect(preset.directory == "/tmp")
    }

    /// A name with nothing under it, or a relative shell or directory, is a
    /// typo. It is kept out of the menu rather than offered as something that
    /// will fail at spawn time — the same reason `Spawn` insists on an
    /// absolute path.
    @Test("unusable presets are not offered")
    func unusablePresetsAreDropped() {
        let (empty, _) = Configuration.parse("preset.blank.env. = x")
        #expect(empty.presets.isEmpty)

        let (relativeShell, _) = Configuration.parse("preset.p.shell = bash")
        #expect(relativeShell.presets.isEmpty)

        let (relativeDirectory, _) = Configuration.parse("preset.p.directory = src")
        #expect(relativeDirectory.presets.isEmpty)
    }

    /// Not offered is not deleted: the file is the user's, and the next save
    /// — any change in Settings — used to drop every line of such a preset.
    @Test("an unusable preset's lines survive a save verbatim")
    func unusablePresetLinesSurviveASave() {
        let text = """
            preset.work.shell = zsh
            preset.work.directory = ~/src
            preset.notes.directory = docs
            preset.ok.directory = /tmp
            """
        let (parsed, unknown) = Configuration.parse(text)
        #expect(parsed.presets.map(\.name) == ["ok"])
        var changed = parsed
        changed.fontSize = 15
        let written = changed.serialized(preserving: unknown)
        #expect(written.contains("preset.work.shell = zsh"))
        #expect(written.contains("preset.work.directory = ~/src"))
        #expect(written.contains("preset.notes.directory = docs"))
        #expect(written.contains("preset.ok.directory = /tmp"))
        let (reread, rereadUnknown) = Configuration.parse(written)
        #expect(reread.presets.map(\.name) == ["ok"])
        #expect(rereadUnknown.count == unknown.count)
    }

    /// A variable name with `=` or NUL in it cannot go into an environment at
    /// all. The *file format* already prevents the first case — a line splits
    /// at its first `=`, so `preset.p.env.A=B = x` parses as the variable `A`
    /// with the value `B = x` — so the guard is asserted directly on the
    /// entry point rather than through a line that cannot express the case.
    @Test("an impossible variable name is refused")
    func badVariableNames() {
        var preset = Preset(name: "p")
        for field in ["env.A=B", "env.", "env.A\u{0}B"] {
            let accepted = preset.apply(field: field, value: "x")
            #expect(!accepted, "\(field) should be refused")
        }
        #expect(preset.environment.isEmpty)
        let ok = preset.apply(field: "env.OK", value: "x")
        #expect(ok)

        // What the file format actually produces for that line.
        let (parsed, _) = Configuration.parse("preset.p.env.A=B = x")
        #expect(parsed.presets.first?.environment == ["A": "B = x"])
    }

    @Test("presets keep the file's order")
    func orderIsPreserved() {
        let (parsed, _) = Configuration.parse(
            """
            preset.zeta.directory = /tmp
            preset.alpha.directory = /var
            """)
        #expect(parsed.presets.map(\.name) == ["zeta", "alpha"])
    }

    @Test("a preset survives a write and re-read")
    func roundTrip() {
        let (parsed, _) = Configuration.parse(
            """
            preset.api.shell = /bin/bash
            preset.api.directory = /tmp
            preset.api.env.API_ENV = staging
            """)
        let (reparsed, unknown) = Configuration.parse(parsed.serialized())
        #expect(unknown.isEmpty)
        #expect(reparsed.presets == parsed.presets)
    }

    /// A key from a newer version is preserved rather than dropped — the same
    /// rule the theme keys follow, so an older Corta writing the file does not
    /// silently delete a newer one's settings.
    @Test("an unknown preset field is preserved")
    func unknownFieldsSurvive() {
        let (_, unknown) = Configuration.parse("preset.p.colour = blue")
        #expect(unknown.contains { $0.0 == "preset.p.colour" })
    }
}

/// The preset menu: present only when presets exist, and describing each one.
@MainActor
struct PresetMenuTests {
    @Test("the summary says what the preset will do") func summary() {
        var preset = Preset(name: "api")
        preset.shell = "/bin/bash"
        preset.directory = "/tmp"
        preset.environment = ["API_ENV": "staging"]
        let summary = AppDelegate.summary(of: preset)
        #expect(summary.contains("/bin/bash"))
        #expect(summary.contains("/tmp"))
        #expect(summary.contains("API_ENV"))
    }

    /// An empty submenu is a promise of a feature the user has not set up.
    @Test("no presets means no rows") func emptyMenuHasNoRows() {
        let delegate = AppDelegate()
        let menu = NSMenu(title: AppDelegate.presetMenuTitle)
        delegate.rebuildPresetMenu(menu)
        #expect(menu.items.isEmpty == ConfigurationStore.shared.configuration.presets.isEmpty)
    }

    /// **Found by running the app, not by a test.** A submenu's parent item
    /// carries no action, so `validateMenuItem` is never asked about it and
    /// AppKit enables it unconditionally: the row sat there enabled, opening
    /// an empty menu. Hiding is the one thing automatic enabling does not
    /// override.
    @Test("the row is hidden, not merely disabled, when there are no presets")
    func emptyPresetRowIsHidden() throws {
        let menu = try #require(NSApp.mainMenu)
        let shell = try #require(
            menu.items.first { $0.title == L10n.text("menu.shell") || $0.title == "Shell" }?.submenu)
        let row = try #require(shell.items.first { $0.title == AppDelegate.presetMenuTitle })
        let hasPresets = !ConfigurationStore.shared.configuration.presets.isEmpty
        #expect(row.isHidden == !hasPresets)
    }

    nonisolated struct InvalidPresetCase: Sendable, CustomTestStringConvertible {
        let label: String
        let preset: Preset

        var testDescription: String { label }
    }

    nonisolated private static let invalidPresetCases: [InvalidPresetCase] = {
        func make(
            _ label: String, name: String = "valid", shell: String? = nil,
            directory: String? = "/tmp", arguments: [String] = [],
            environment: [String: String] = [:]
        ) -> InvalidPresetCase {
            var preset = Preset(name: name)
            preset.shell = shell
            preset.directory = directory
            preset.arguments = arguments
            preset.environment = environment
            return InvalidPresetCase(label: label, preset: preset)
        }
        return [
            make("empty-name", name: ""),
            make("space-in-name", name: "my preset"),
            make("dot-in-name", name: "a.b"),
            make("equals-in-name", name: "a=b"),
            make("hash-in-name", name: "a#b"),
            make("empty-body", directory: nil),
            make("relative-shell", shell: "zsh"),
            make("relative-directory", directory: "src"),
            make("whitespace-argument", arguments: ["-l", "two words"]),
            make("empty-argument", arguments: [""]),
            make("equals-in-env-key", environment: ["A=B": "1"]),
            make("space-in-env-key", environment: ["A B": "1"]),
        ]
    }()

    @Test("SettingsModel.savePreset rejects invalid names, paths, args, and env keys without modifying config",
          arguments: Self.invalidPresetCases)
    func savePresetRejectsInvalidInputsAndPreservesConfig(_ testCase: InvalidPresetCase) throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let original = "rows = 33\n"
        try original.write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)
        #expect(model.savePreset(testCase.preset, replacing: nil) == .invalid)
        #expect(store.configuration.presets.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test("SettingsModel supports preset create, duplicate rejection, rename via replacing, and removal")
    func savePresetSupportsCreateDuplicateRejectRenameAndRemove() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)

        var first = Preset(name: "api")
        first.shell = "/bin/zsh"
        first.arguments = ["-l"]
        first.directory = "/tmp"
        first.environment = ["API_ENV": "dev"]
        #expect(model.savePreset(first, replacing: nil) == .saved)
        #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.presets == [first])

        // Duplicate name is rejected without modifying the existing preset.
        var duplicate = Preset(name: "api")
        duplicate.directory = "/var"
        #expect(model.savePreset(duplicate, replacing: nil) == .invalid)
        #expect(store.configuration.presets == [first])

        // Rename via replacing updates in place and persists.
        var renamed = first
        renamed.name = "backend"
        renamed.environment["API_ENV"] = "prod"
        #expect(model.savePreset(renamed, replacing: "api") == .saved)
        #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.presets == [renamed])

        // Removal clears the preset cleanly from disk.
        model.removePreset("backend")
        await model.waitForPendingEdits()
        #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.presets.isEmpty)
    }
}
