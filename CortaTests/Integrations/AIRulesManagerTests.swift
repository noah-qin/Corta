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

    // Rebuild the v4 variants from their exact differences in preview history.
    private var mergedV4: String {
        "<!-- corta-sim-start v4 -->\n" + AIRulesManager.promptBody + "\n" + AIRulesManager.endMarker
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
        #expect(AIRulesManager.templateVersion == 5)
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
