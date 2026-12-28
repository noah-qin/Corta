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

    @Test("outdated block is detected and updated without disturbing surrounding text")
    func updatesOutdatedBlock() throws {
        let home = try makeTempHome()
        defer { try? FileManager.default.removeItem(at: home) }

        let manager = AIRulesManager(homeDirectory: home)
        let target = AIAgentKind.geminiCLI.fileURL(in: home)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldContent = """
            # Header

            <!-- corta-sim-start v0 -->
            Old content
            <!-- corta-sim-end -->

            # Footer
            """
        try oldContent.write(to: target, atomically: true, encoding: .utf8)

        #expect(manager.status(for: .geminiCLI) == .outdated)
        #expect(manager.installOrUpdate(for: .geminiCLI) == nil)
        #expect(manager.status(for: .geminiCLI) == .installed)

        let updated = try String(contentsOf: target, encoding: .utf8)
        #expect(updated.contains("# Header"))
        #expect(updated.contains("# Footer"))
        #expect(!updated.contains("Old content"))
        #expect(updated.contains(AIRulesManager.managedBlock))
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
