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

/// Read back the managed blocks after a write. A timeout has no fresh snapshot,
/// so it cannot count an earlier installation as a successful write.
nonisolated struct SimulatorRuleResult: Sendable {
    let statuses: [AIAgentKind: AIRuleStatus]?
    let completed: [AIAgentKind]
    private let errors: [String]

    static let timeout = SimulatorRuleResult(targets: [], failures: [:], statuses: nil)

    init(targets: [AIAgentKind], failures: [AIAgentKind: String], statuses: [AIAgentKind: AIRuleStatus]?) {
        self.statuses = statuses
        completed = targets.filter { failures[$0] == nil && statuses?[$0] == .installed }
        errors = targets.compactMap { agent in
            if let error = failures[agent] { return "\(agent.displayName): \(error)" }
            guard statuses?[agent] != .installed else { return nil }
            return agent.displayName + " · ~/" + agent.relativeFilePath
        }
    }

    var succeeded: Bool { !completed.isEmpty && errors.isEmpty }

    @MainActor var notice: RowStatus {
        if statuses == nil { return RowStatus(kind: .failed, message: L10n.text("simulator.aiRules.timedOut")) }
        if succeeded { return RowStatus(kind: .adjusted, message: L10n.text("simulator.aiRules.updated")) }
        return RowStatus(kind: .failed, message: errors.joined(separator: "\n"))
    }
}
