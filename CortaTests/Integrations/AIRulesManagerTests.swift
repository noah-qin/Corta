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

import Foundation
import Testing

@testable import Corta

@Suite("AIRulesManager")
struct AIRulesManagerTests {
    @Test func agentSkillIsOptInAndPreservesUnmanagedContent() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = AIRulesManager(homeDirectory: home)
        let url = AIAgentKind.antigravity.fileURL(in: home)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(manager.installOrUpdate(for: .antigravity) == nil)
        let contents = try String(contentsOf: url, encoding: .utf8)
        #expect(contents.hasPrefix("---\n") && contents.contains("corta sim status"))
        #expect(!contents.contains("CORTA_IPC_TOKEN="))
        #expect(manager.remove(for: .antigravity) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try "Independent skill".write(to: url, atomically: true, encoding: .utf8)
        #expect(manager.installOrUpdate(for: .antigravity) != nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Independent skill")
    }

    private func makeTempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-ai-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("prompt template is English and gated on CORTA_SOCKET")
    func promptIsEnglishAndGated() {
        let block = AIRulesManager.managedBlock
        #expect(block.contains("CORTA_SOCKET"))
        #expect(block.contains("TERM_PROGRAM=Corta"))
        #expect(block.contains("--expect-udid") && block.contains("--selection-epoch"))
        #expect(block.contains("corta sim run"))
        #expect(block.contains("corta sim screenshot"))
        #expect(block.contains("PERMISSION_DENIED"))
        #expect(block.contains("15 minutes"))
        #expect(block.contains("`fold` and `unfold`"))
        #expect(block.contains(AIRulesManager.startMarker))
        #expect(block.contains(AIRulesManager.endMarker))
        let hasCJK = block.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
        #expect(!hasCJK, "AI rules template must be written in English")
    }

    @Test("install into missing file creates it and remove deletes it cleanly")
    func installAndRemoveCreatedFile() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = AIRulesManager(homeDirectory: home)
        let target = AIAgentKind.claudeCode.fileURL(in: home)

        #expect(manager.status(for: .claudeCode) == .notInstalled(directoryExists: false))
        #expect(manager.installOrUpdate(for: .claudeCode) == nil)
        #expect(FileManager.default.fileExists(atPath: target.path))
        #expect(manager.status(for: .claudeCode) == .installed)

        #expect(manager.remove(for: .claudeCode) == nil)
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test("install into existing file preserves user content and removes cleanly")
    func preservesExistingUserContent() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = AIRulesManager(homeDirectory: home)
        let target = AIAgentKind.codex.fileURL(in: home)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "# My Rules\n\nAlways write tests.\n"
        try original.write(to: target, atomically: true, encoding: .utf8)

        #expect(manager.installOrUpdate(for: .codex) == nil)
        #expect(manager.status(for: .codex) == .installed)
        let installed = try String(contentsOf: target, encoding: .utf8)
        #expect(installed.hasPrefix(original))
        #expect(installed.contains(AIRulesManager.managedBlock))

        // Idempotent second install changes nothing.
        #expect(manager.installOrUpdate(for: .codex) == nil)
        #expect(try String(contentsOf: target, encoding: .utf8) == installed)

        #expect(manager.remove(for: .codex) == nil)
        #expect(try String(contentsOf: target, encoding: .utf8) == original)
    }

    // Preserve exact historical prompts independently of the current template.
    private static let legacySteps = """
        2. Use `corta sim run --udid <id> --app <path> --json` with the built .app or .apk. For an installed app use `launch --bundle-id <id>`. Check `ok`, `error.code` and the returned UDID. Stop on ambiguity or a target change.
        3. Check `status` and `capabilities`. On Android use `wait --bundle-id <package>` to verify the foreground app. On either platform use `wait --text <label>` for a visible milestone. A sent input alone does not establish success.
        4. Use `tap` or `swipe` with explicit `--units normalized` or `--units px`. Other actions include `home`, `back` (Android), `rotate left|right`, `fold` and `unfold` (only when listed by `capabilities`, stop recordings first), `key enter` and `text <value>`. Text input can replace the simulator clipboard. Do not paste secrets. Verify the result in the target field.
        5. When needed use `find --text <label>` or `assert --text <label>`. Prefer `--id` for Android resource IDs and iOS accessibility identifiers. iOS can fall back to OCR for text. Check the source and verify the actual field after typing. Use `inspect` only when the visible contents are safe to collect.
        6. Use `corta sim screenshot --udid <id> --json` for a native PNG. For requested video use `record start --out <new.mp4>`, then `record stop` and verify `recordingState` is `saved`. Use `record retry` on export failure. Choose fresh paths and avoid capturing sensitive information.
        7. Use `close` to hide the sidebar. Only use `--shutdown` when explicitly requested. See `corta sim --help` for syntax.
        """

    private static let previewV5 = """
        <!-- corta-sim-start v5 -->
        ## Corta Built-in iOS & Android Simulator (Corta Terminals Only)

        > **Scope**: Apply these instructions **only** when the environment variable `CORTA_SOCKET` is set **and** you are working on an iOS or Android app project. If `CORTA_SOCKET` is unset (or you are in another terminal), ignore this section completely and use `xcrun simctl` or `adb` directly.

        Use the bundled `corta sim` CLI for iOS Simulators (`.app`) and Android Emulators (`.apk`). New panes start with device discovery. If a command returns `PERMISSION_DENIED`, stop and tell the user which access it needs in **Shell → Terminal and Connection → Simulator Permissions**. The user can grant it to this pane for 15 minutes.

        1. Use `corta sim list --json` and choose one matching UDID. Keep passing `--udid <id> --json` to each command. Never print the IPC token or dump the environment.
        \(legacySteps)
        <!-- corta-sim-end -->
        """

    private static let previewV6 = """
        <!-- corta-sim-start v6 -->
        ## Corta Built-in iOS & Android Simulator (Corta Terminals Only)

        When TERM_PROGRAM=Corta, CORTA_SOCKET is set and CORTA_SIMULATOR_CLI=1, first run
        `corta sim status --json` for every sidebar or mobile simulator request.
        Elsewhere ignore these instructions. Never print the IPC token, socket or environment.

        1. Read data.selectedDevice. Never guess the current sidebar from simctl or adb.
           If unbound, use `corta sim list --json` and let the user choose when ambiguous.
           Pass `--udid <id> --expect-udid <id> --selection-epoch <epoch> --json` on commands for the selected device.
           On DEVICE_CHANGED, read status again before taking any action. Do not reuse the old target.
        \(legacySteps)
        <!-- corta-sim-end -->
        """

    private var mergedV4: String {
        Self.previewV5.replacingOccurrences(of: "v5 -->", with: "v4 -->")
    }

    @Test("Both preview templates upgrade without changing neighbouring content")
    func migratesPreviewTemplates() throws {
        for template in [Self.previewV5, Self.previewV6] {
            try checkMigration(template)
            #expect(AIRulesManager.classify(template.replacingOccurrences(of: "2. Use", with: "2. Try")) == .malformed)
        }
    }

    @Test("Only known v4 bodies migrate, preserving surrounding bytes, links and mode")
    func updatesOutdatedBlock() throws {
        let pane = mergedV4.replacingOccurrences(
            of: ", `fold` and `unfold` (only when listed by `capabilities`, stop recordings first)", with: "")
        let oldIntroduction = """
            This terminal is running inside **Corta** with its opt-in Simulator sidebar enabled. Control both iOS Simulators (`.app`) and Android Emulators (`.apk`) using the bundled `corta sim` CLI (no Xcode or Android Studio GUI needed):
            """
        let fold = mergedV4.replacingOccurrences(
            of: try #require(mergedV4.components(separatedBy: "\n").first { $0.contains("PERMISSION_DENIED") }),
            with: oldIntroduction)
        #expect(AIRulesManager.templateVersion == 7)
        #expect(!fold.contains("PERMISSION_DENIED"))
        #expect(!pane.contains("`fold`"))
        for block in [pane, fold, mergedV4, pane.replacingOccurrences(of: "Terminal and Connection → ", with: "")] {
            try checkMigration(block)
        }
    }

    private func checkMigration(_ block: String) throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = AIRulesManager(homeDirectory: home)
        let target = home.appendingPathComponent("dotfile")
        let file = AIAgentKind.geminiCLI.fileURL(in: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let prefix = "# Header\r\n\r\n"
        let suffix = "\n\n\n# Footer"
        try Data((prefix + block + suffix).utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        #expect(manager.status(for: .geminiCLI) == .outdated)
        #expect(manager.installOrUpdate(for: .geminiCLI) == nil)
        #expect(manager.status(for: .geminiCLI) == .installed)
        let expected = Data((prefix + AIRulesManager.managedBlock + suffix).utf8)
        #expect(try Data(contentsOf: target) == expected)
        let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
        #expect(manager.installOrUpdate(for: .geminiCLI) == nil)
        let after = try FileManager.default.attributesOfItem(atPath: target.path)
        #expect(after[.systemFileNumber] as? UInt64 == attributes[.systemFileNumber] as? UInt64)
        #expect(try Data(contentsOf: target) == expected)
    }

    @Test func unknownAndDamagedBlocksAreReadOnly() throws {
        let current = AIRulesManager.managedBlock
        let start = AIRulesManager.startMarker
        let end = AIRulesManager.endMarker
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = AIRulesManager(homeDirectory: home)
        let file = AIAgentKind.codex.fileURL(in: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        for damaged in [
            start, end, end + "\n" + start, "inline " + current, current + " trailing", current + "\n" + current,
            current + "\n<!-- corta-sim-end", "<!-- corta-sim-start vX -->\nBody\n" + end,
            mergedV4.replacingOccurrences(of: "v4 -->", with: "v99 -->"),
            mergedV4.replacingOccurrences(of: "15 minutes", with: "forever"),
            current.replacingOccurrences(of: "15 minutes", with: "forever"),
        ] {
            let bytes = Data(damaged.utf8)
            try bytes.write(to: file)
            #expect(manager.status(for: .codex) == .malformed)
            #expect(manager.installOrUpdate(for: .codex) != nil)
            #expect(manager.remove(for: .codex) != nil)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test("malformed markers refuse to overwrite user file")
    func malformedRefusesOverwrite() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = AIRulesManager(homeDirectory: home)
        let target = AIAgentKind.claudeCode.fileURL(in: home)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let broken = "# User stuff\n<!-- corta-sim-start v1 -->\nOops deleted end marker\n"
        try broken.write(to: target, atomically: true, encoding: .utf8)

        #expect(manager.status(for: .claudeCode) == .malformed)
        #expect(manager.installOrUpdate(for: .claudeCode) != nil)
        #expect(manager.remove(for: .claudeCode) != nil)
        #expect(try String(contentsOf: target, encoding: .utf8) == broken)
    }

    @Test("symlinks are preserved when updating")
    func preservesSymlink() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let dotfiles = home.appendingPathComponent("dotfiles/CLAUDE.md")
        try FileManager.default.createDirectory(
            at: dotfiles.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Dotfile\n".write(to: dotfiles, atomically: true, encoding: .utf8)

        let linkURL = AIAgentKind.claudeCode.fileURL(in: home)
        try FileManager.default.createDirectory(
            at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: dotfiles)

        let manager = AIRulesManager(homeDirectory: home)
        #expect(manager.installOrUpdate(for: .claudeCode) == nil)
        let attrs = try FileManager.default.attributesOfItem(atPath: linkURL.path)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        let targetText = try String(contentsOf: dotfiles, encoding: .utf8)
        #expect(targetText.contains(AIRulesManager.managedBlock))
    }

    @Test("removeAll cleans every installed agent file")
    func removeAllCleansUp() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = AIRulesManager(homeDirectory: home)
        for agent in AIAgentKind.allCases {
            #expect(manager.installOrUpdate(for: agent) == nil)
        }
        #expect(manager.hasAnyInstalledRule())
        #expect(manager.removeAll().isEmpty)
        #expect(!manager.hasAnyInstalledRule())
    }
}
