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
import Synchronization
import Testing

@testable import Corta

@MainActor
struct AIRuleGuideTests {
    private let success = SimulatorRuleResult(
        targets: [.codex], failures: [:], statuses: [.codex: .installed])

    private func start(_ selected: Set<AIAgentKind> = [.codex]) -> SimulatorRuleGuide {
        var guide = SimulatorRuleGuide()
        guide.advance(ready: true)
        guide.selected = selected
        return guide
    }

    private func begin(_ guide: inout SimulatorRuleGuide) throws -> AIRuleOperation {
        let operation = guide.begin(ready: true)
        return try #require(operation)
    }

    @Test func singleRemovalIdentifiesReadOnlyRuleWithoutExposingHome() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let manager = AIRulesManager(homeDirectory: home)
        let agent = AIAgentKind.geminiCLI
        let file = agent.fileURL(in: home)
        try #require(manager.installOrUpdate(for: agent) == nil)
        let installed = try Data(contentsOf: file)
        try files.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        let failure = try #require(manager.remove(for: agent))
        let notice = SettingsModel.aiRuleRemovalFailure(for: agent, detail: failure)
        #expect(notice.kind == .failed)
        #expect(notice.message.contains("~/.gemini/GEMINI.md"))
        #expect(notice.message.contains(failure))
        #expect(!notice.message.contains(home.path))
        #expect(try Data(contentsOf: file) == installed)

        let pathError = SettingsModel.aiRuleRemovalFailure(for: agent, detail: file.path)
        #expect(pathError.message == L10n.format("simulator.aiRules.removeFailed", "~/.gemini/GEMINI.md"))
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(manager.remove(for: agent) == nil)
        #expect(!files.fileExists(atPath: file.path))
    }

    @Test func retryOnlyFailedFile() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let blocked = AIAgentKind.codex.fileURL(in: home)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)

        var guide = start([.codex, .claudeCode])
        let commits = Mutex(0)
        let operation = AIRuleOperation { commits.withLock { $0 += 1 } }
        let started = guide.begin(ready: true, operation: operation)
        let first = try #require(started)
        let batch = SimulatorRuleBatch([.claudeCode, .codex])
        let partial = batch.run(AIRulesManager(homeDirectory: home, operation: first))
        #expect(guide.writing)
        guide.back()
        guide.skip(ready: true)
        #expect(guide.step == .aiRules)
        guide.finish(partial, for: first, ready: true)
        #expect(guide.notice.kind == .failed)
        #expect(guide.notice.message.contains("Claude Code"))
        #expect(guide.notice.message.contains("Codex"))
        #expect(guide.selected == [.codex])
        #expect(guide.applied == ["Claude Code"])

        #expect(commits.withLock { $0 } == 1)
        guide.skip(ready: true)
        #expect(guide.summary.count == 2)
        guide.back()
        #expect(commits.withLock { $0 } == 1)
        try FileManager.default.removeItem(at: blocked)
        let next = AIRuleOperation { commits.withLock { $0 += 1 } }
        let resumed = guide.begin(ready: true, operation: next)
        let retry = try #require(resumed)
        let result = SimulatorRuleBatch(Array(guide.selected)).run(
            AIRulesManager(homeDirectory: home, operation: retry))
        #expect(result.completed == [.codex])
        #expect(commits.withLock { $0 } == 2)
        guide.finish(result, for: retry, ready: true)
        #expect(guide.step == .ready)
        #expect(!guide.skipped)
        #expect(guide.applied == ["Claude Code", "Codex"])
        #expect(guide.selected.isEmpty)
        guide.back()
        #expect(guide.step == .aiRules)
        #expect(guide.selected.isEmpty)
    }

    @Test func skippingRetainsVerifiedFailedAndUnattemptedTargets() throws {
        var guide = start([.claudeCode, .codex])
        let first = try begin(&guide)
        let partial = SimulatorRuleResult(
            targets: [.claudeCode, .codex], failures: [.codex: "denied"], statuses: [.claudeCode: .installed])
        guide.finish(partial, for: first, ready: true)
        guide.selected.insert(.geminiCLI)
        guide.skip(ready: true)
        let summary = guide.summary
        #expect(summary.count == 3)
        #expect(summary.first?.contains("Claude Code") == true)
        #expect(summary.contains(L10n.format("settings.rulesSkipped", "Gemini CLI")))
        #expect(summary.contains(L10n.format("settings.rulesUnconfirmed", "Codex: denied")))
        guide.finish(success, for: first, ready: true)
        #expect(guide.summary == summary)
        guide.back()
        guide.selected = [.claudeCode, .codex]
        let retry = try begin(&guide)
        #expect(guide.selected == [.codex])
        guide.finish(success, for: retry, ready: true)
        #expect(guide.summary.count == 1)
        #expect(guide.applied == ["Claude Code", "Codex"])
        guide.back()
        guide.selected.insert(.codex)
        let duplicate = guide.begin(ready: true)
        #expect(duplicate == nil)
    }

    @Test func interruptedBatchRetainsOnlyFreshReadbacks() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let manager = AIRulesManager(homeDirectory: home)
        try #require(manager.installOrUpdate(for: .geminiCLI) == nil)
        let batch = SimulatorRuleBatch([.geminiCLI, .codex])
        let paused = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let operation = AIRuleOperation {
            paused.signal()
            resume.wait()
        }
        defer { resume.signal() }
        PathProbe.run {
            _ = batch.run(AIRulesManager(homeDirectory: home, operation: operation))
            finished.signal()
        }
        try #require(paused.wait(timeout: .now() + 5) == .success)
        operation.cancel()
        let timeout = batch.result(timedOut: true)
        #expect(timeout.completed == [.geminiCLI])
        #expect(!timeout.succeeded)
        #expect(manager.installOrUpdate(for: .codex) == nil)
        resume.signal()
        try #require(finished.wait(timeout: .now() + 5) == .success)
        #expect(batch.result(timedOut: true).completed == [.geminiCLI])
    }

    @Test func timeoutKeepsVerifiedFilesAndRejectsLateReplies() throws {
        var guide = start([.codex, .geminiCLI])
        let first = try begin(&guide)
        let timeout = SimulatorRuleResult(
            targets: [.geminiCLI, .codex], failures: [:], statuses: [.geminiCLI: .installed], timedOut: true)
        guide.finish(timeout, for: first, ready: true)
        #expect(guide.step == .aiRules)
        #expect(guide.notice.kind == .failed)
        #expect(guide.selected == [.codex])
        guide.skip(ready: true)
        #expect(guide.summary.contains { $0.contains(L10n.text("simulator.aiRules.timedOut")) })
        guide.back()
        let retry = try begin(&guide)
        guide.finish(success, for: first, ready: true)
        #expect(guide.writing)
        #expect(guide.selected == [.codex])
        guide.finish(success, for: retry, ready: true)
        guide.finish(.timeout, for: first, ready: true)
        #expect(guide.step == .ready)
        #expect(guide.notice.kind == .adjusted)
    }

    @Test func cancelDisownsTheWriteAndItsCallback() throws {
        var guide = start()
        let operation = try begin(&guide)
        guide.cancel()
        #expect(operation.isCancelled)
        guide.finish(success, for: operation, ready: true)
        #expect(!guide.writing)
        #expect(guide.step == .aiRules)
        #expect(guide.applied.isEmpty)
        #expect(guide.selected == [.codex])
    }

    @Test func serviceLossBlocksSuccessAndNavigation() throws {
        var guide = start()
        let operation = try begin(&guide)
        guide.finish(success, for: operation, ready: false)
        #expect(guide.step == .aiRules)
        #expect(guide.notice.kind == .failed)
        #expect(guide.selected.isEmpty)
        guide.skip(ready: false)
        #expect(guide.step == .aiRules)
        guide.back()
        guide.advance(ready: false)
        #expect(guide.step == .overview)
        guide.advance(ready: true)
        guide.skip(ready: true)
        #expect(guide.skipped)
        #expect(guide.step == .ready)
    }
}
