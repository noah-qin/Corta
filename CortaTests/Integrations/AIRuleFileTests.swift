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

@Suite(.serialized)
struct AIRuleFileTests {
    private func withHome(_ run: (URL, URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = AIAgentKind.codex.fileURL(in: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try run(home, file)
    }

    @Test(arguments: [
        AIRulesManager.createdHeader + "\n\n", "", "  \t", "\n\n", "a", "a\n", "a\n\n\n",
        "a\r\nb\r\n", "a\r\nb", " \t\r\n\r\n",
    ])
    func roundTrip(_ original: String) throws {
        try withHome { home, file in
            let manager = AIRulesManager(homeDirectory: home)
            let bytes = Data(original.utf8)
            try bytes.write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
            #expect(manager.installOrUpdate(for: .codex) == nil)
            #expect(try Data(contentsOf: file).starts(with: bytes))
            #expect(manager.status(for: .codex) == .installed)
            #expect(manager.remove(for: .codex) == nil)
            #expect(try Data(contentsOf: file) == bytes)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect(attributes[.posixPermissions] as? Int == 0o640)
        }
    }

    @Test(arguments: ["", "  \n", "# Dotfile\n\n", AIRulesManager.createdHeader + "\n\n"
        + AIRulesManager.managedBlock + "\n"])
    func linkTargetSurvives(_ original: String) throws {
        try withHome { home, file in
            let target = home.appendingPathComponent("rules")
            try Data(original.utf8).write(to: target)
            try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: "../rules")
            let manager = AIRulesManager(homeDirectory: home)
            #expect(manager.installOrUpdate(for: .codex) == nil)
            #expect(manager.remove(for: .codex) == nil)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == "../rules")
            let expected = original.contains(AIRulesManager.managedBlock) ? "" : original
            #expect(try Data(contentsOf: target) == Data(expected.utf8))
        }
    }

    @Test(arguments: [false, true])
    func externalChangeBeforeCommit(removing: Bool) throws {
        try withHome { home, file in
            if removing {
                try #require(AIRulesManager(homeDirectory: home).installOrUpdate(for: .codex) == nil)
            } else {
                try Data("original".utf8).write(to: file)
            }
            let external = Data("external".utf8)
            let operation = AIRuleOperation { try external.write(to: file) }
            let manager = AIRulesManager(homeDirectory: home, operation: operation)
            let error = removing ? manager.remove(for: .codex) : manager.installOrUpdate(for: .codex)
            #expect(error != nil)
            #expect(try Data(contentsOf: file) == external)
        }
    }

    @Test func creationRace() throws {
        try withHome { home, file in
            let operation = AIRuleOperation { try Data("external".utf8).write(to: file) }
            let manager = AIRulesManager(homeDirectory: home, operation: operation)
            #expect(manager.installOrUpdate(for: .codex) != nil)
            let actual = try Data(contentsOf: file)
            #expect(actual == Data("external".utf8))
        }
    }

    @Test(arguments: [false, true])
    func retargetedLink(removing: Bool) throws {
        try withHome { home, file in
            let first = home.appendingPathComponent("first")
            let second = home.appendingPathComponent("second")
            let original = removing ? AIRulesManager.managedBlock : "original"
            for url in [first, second] { try Data(original.utf8).write(to: url) }
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: first)
            let operation = AIRuleOperation {
                try FileManager.default.removeItem(at: file)
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: second)
            }
            let manager = AIRulesManager(homeDirectory: home, operation: operation)
            let error = removing ? manager.remove(for: .codex) : manager.installOrUpdate(for: .codex)
            #expect(error != nil)
            for url in [first, second] { #expect(try Data(contentsOf: url) == Data(original.utf8)) }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == second.path)
        }
    }

    @Test(arguments: [false, true])
    func timeoutThenRetry(removing: Bool) throws {
        try withHome { home, file in
            let manager = AIRulesManager(homeDirectory: home)
            if removing { try #require(manager.installOrUpdate(for: .codex) == nil) }
            let paused = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            let operation = AIRuleOperation {
                paused.signal()
                resume.wait()
            }
            defer { resume.signal() }
            let result = operation.answer(timeout: .nanoseconds(0), home: home) { old in
                defer { finished.signal() }
                return removing ? old.remove(for: .codex) : old.installOrUpdate(for: .codex)
            }
            #expect(result == nil)
            try #require(paused.wait(timeout: .now() + 5) == .success)
            // Keep the same bytes and inode for the late delete. Only cancellation
            // can protect this successful retry from the abandoned worker.
            #expect(manager.installOrUpdate(for: .codex) == nil)
            resume.signal()
            try #require(finished.wait(timeout: .now() + 5) == .success)
            #expect(manager.status(for: .codex) == .installed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
                == [file.lastPathComponent])
        }
    }
}

extension AIRuleFileTests {
    @Test func readOnlyFileCanBeRetriedWithoutRepeatingSuccessfulTargets() throws {
        try withHome { home, file in
            let manager = AIRulesManager(homeDirectory: home)
            let original = Data("Local instructions\n".utf8)
            try original.write(to: file)
            let files = FileManager.default
            try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
            let result = SimulatorRuleBatch([.codex, .antigravity]).run(manager)
            #expect(result.completed == [.antigravity])
            #expect(result.errors.map(\.agent) == [.codex])
            #expect(try Data(contentsOf: file) == original)
            let skill = AIAgentKind.antigravity.fileURL(in: home)
            let installed = try Data(contentsOf: skill)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(manager.installOrUpdate(for: .codex) == nil)
            let updated = try Data(contentsOf: file)
            #expect(updated != original)
            #expect(try Data(contentsOf: skill) == installed)
            try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
            #expect(manager.removeAll() == [manager.displayPath(for: .codex)])
            #expect(try Data(contentsOf: file) == updated)
            #expect(!files.fileExists(atPath: skill.path))
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(manager.remove(for: .codex) == nil)
            #expect(try Data(contentsOf: file) == original)
        }
    }
}
