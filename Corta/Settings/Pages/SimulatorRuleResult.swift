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

/// Only readbacks from this attempt can count as completed.
nonisolated struct SimulatorRuleResult: Sendable {
    let statuses: [AIAgentKind: AIRuleStatus]?
    let completed: [AIAgentKind]
    let errors: [(agent: AIAgentKind, detail: String)]
    let timedOut: Bool

    static let timeout = SimulatorRuleResult(targets: [], failures: [:], statuses: nil)

    init(
        targets: [AIAgentKind], failures: [AIAgentKind: String], statuses: [AIAgentKind: AIRuleStatus]?,
        timedOut: Bool = false
    ) {
        self.timedOut = timedOut || statuses == nil
        self.statuses = statuses
        completed = targets.filter { failures[$0] == nil && statuses?[$0] == .installed }
        errors = targets.compactMap { agent in
            if let error = failures[agent] { return (agent, "\(agent.displayName): \(error)") }
            guard statuses?[agent] != .installed else { return nil }
            return (agent, agent.displayName + " · ~/" + agent.relativeFilePath)
        }
    }

    var succeeded: Bool { !timedOut && !completed.isEmpty && errors.isEmpty }

    @MainActor var notice: RowStatus {
        if succeeded { return RowStatus(kind: .adjusted, message: L10n.text("simulator.aiRules.updated")) }
        var lines = completed.map { $0.displayName + " · " + L10n.text("simulator.aiRules.statusInstalled") }
        if timedOut { lines.append(L10n.text("simulator.aiRules.timedOut")) }
        return RowStatus(kind: .failed, message: (lines + errors.map(\.detail)).joined(separator: "\n"))
    }
}

/// Publish each verified result before touching the next file. If that
/// file stalls, the caller can still retry just the unconfirmed targets.
nonisolated final class SimulatorRuleBatch: Sendable {
    private struct Progress {
        var failures: [AIAgentKind: String] = [:]
        var statuses: [AIAgentKind: AIRuleStatus] = [:]
    }

    private let progress = Mutex(Progress())
    private let targets: [AIAgentKind]

    init(_ targets: [AIAgentKind]) { self.targets = targets }

    func run(_ manager: AIRulesManager) -> SimulatorRuleResult {
        for agent in targets {
            guard !manager.operation.isCancelled else { break }
            let failure = manager.installOrUpdate(for: agent)
            let status = manager.status(for: agent)
            progress.withLock {
                guard !manager.operation.isCancelled else { return }
                $0.failures[agent] = failure
                $0.statuses[agent] = status
            }
        }
        return result(timedOut: false)
    }

    func result(timedOut: Bool) -> SimulatorRuleResult {
        progress.withLock {
            SimulatorRuleResult(targets: targets, failures: $0.failures, statuses: $0.statuses, timedOut: timedOut)
        }
    }
}

/// Navigation never changes the CLI setting. An explicit enable action
/// and the ordinary Next button both supply a fresh readiness check.
@MainActor
struct SimulatorRuleGuide {
    enum Step: Int, CaseIterable {
        case overview, aiRules, ready
    }

    private(set) var step: Step = .overview
    var selected: Set<AIAgentKind> = []
    var edited = false
    private(set) var completed: [AIAgentKind] = []
    var applied: [String] { completed.map(\.displayName) }
    private(set) var notice = RowStatus()
    private(set) var pending: AIRuleOperation?
    private(set) var skipped = false

    private var unresolved: [AIAgentKind: String] = [:]
    private var skippedNames: [String] = []

    var summary: [String] {
        var lines: [String] = []
        if !applied.isEmpty {
            lines.append(L10n.text("simulator.aiRules.updated") + " " + applied.formatted())
        }
        if !skippedNames.isEmpty {
            lines.append(L10n.format("settings.rulesSkipped", skippedNames.formatted()))
        }
        for agent in AIAgentKind.allCases {
            if let detail = unresolved[agent] {
                lines.append(L10n.format("settings.rulesUnconfirmed", detail))
            }
        }
        return lines.isEmpty ? [L10n.text("simulator.guide.skipped")] : lines
    }

    var writing: Bool { pending != nil }

    mutating func advance(ready: Bool) {
        guard step == .overview, !writing else { return }
        guard ready else {
            unavailable()
            return
        }
        notice = RowStatus()
        step = .aiRules
    }

    mutating func back() {
        guard !writing else { return }
        step = step == .ready ? .aiRules : .overview
    }

    mutating func skip(ready: Bool) {
        guard step == .aiRules, !writing else { return }
        guard ready else {
            unavailable()
            return
        }
        skippedNames = AIAgentKind.allCases.filter {
            selected.contains($0) && unresolved[$0] == nil && !completed.contains($0)
        }.map(\.displayName)
        skipped = true
        step = .ready
    }

    mutating func begin(ready: Bool, operation: AIRuleOperation = AIRuleOperation()) -> AIRuleOperation? {
        guard step == .aiRules, !writing else { return nil }
        selected = selected.filter { !completed.contains($0) }
        guard !selected.isEmpty else { return nil }
        guard ready else {
            unavailable()
            return nil
        }
        edited = true
        skippedNames = []
        skipped = false
        notice = RowStatus()
        pending = operation
        return pending
    }

    mutating func cancel() {
        pending?.cancel()
        pending = nil
    }

    mutating func finish(_ result: SimulatorRuleResult, for operation: AIRuleOperation, ready: Bool) {
        guard pending === operation else { return }
        pending = nil
        for (agent, detail) in result.errors {
            unresolved[agent] = result.timedOut ? detail + " · " + L10n.text("simulator.aiRules.timedOut") : detail
        }
        for agent in result.completed {
            unresolved[agent] = nil
            if !completed.contains(agent) { completed.append(agent) }
            selected.remove(agent)
        }
        notice = result.notice
        guard ready else {
            unavailable()
            if !result.succeeded { notice.message += "\n" + result.notice.message }
            return
        }
        if result.succeeded && selected.isEmpty { step = .ready }
    }

    private mutating func unavailable() {
        notice = RowStatus(kind: .failed, message: L10n.text("simulator.guide.unavailable"))
    }
}
