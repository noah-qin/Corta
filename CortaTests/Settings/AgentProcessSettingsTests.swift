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

import CortaTerminal
import Foundation
import Testing

@testable import Corta

@MainActor
struct AgentProcessSettingsTests {
    @Test("byte boundaries 31, 32, 33, 80, and 81 match macOS and config rules without truncation")
    func byteBoundaries() {
        let len31 = String(repeating: "a", count: 31)
        let len32 = String(repeating: "b", count: 32)
        let len33 = String(repeating: "c", count: 33)
        let len80 = String(repeating: "d", count: 80)
        let len81 = String(repeating: "e", count: 81)

        #expect(Configuration.validateAgentProcesses(len31)
            == .valid(normalized: len31, namesExceedingMacOSLimit: []))
        #expect(Configuration.validateAgentProcesses(len32)
            == .valid(normalized: len32, namesExceedingMacOSLimit: []))
        #expect(Configuration.validateAgentProcesses(len33)
            == .valid(normalized: len33, namesExceedingMacOSLimit: [len33]))
        #expect(Configuration.validateAgentProcesses(len80)
            == .valid(normalized: len80, namesExceedingMacOSLimit: [len80]))
        #expect(Configuration.validateAgentProcesses(len81) == .invalid)

        // Mixed list retains exact full strings and reports only names > 32 UTF-8 bytes.
        #expect(Configuration.validateAgentProcesses(" \(len32) , \(len33) , \(len80) ")
            == .valid(normalized: "\(len32),\(len33),\(len80)", namesExceedingMacOSLimit: [len33, len80]))
    }

    @Test("multibyte Unicode names are measured in UTF-8 bytes, not character counts")
    func multibyteUnicodeByteLimits() {
        let cjk30 = String(repeating: "代", count: 10)  // 10 chars, 30 UTF-8 bytes
        let cjk32 = cjk30 + "ab"                        // 12 chars, 32 UTF-8 bytes
        let cjk33 = String(repeating: "代", count: 11)  // 11 chars, 33 UTF-8 bytes
        let cjk81 = String(repeating: "代", count: 27)  // 27 chars, 81 UTF-8 bytes

        #expect(cjk33.count == 11 && cjk33.utf8.count == 33)
        #expect(cjk81.count == 27 && cjk81.utf8.count == 81)
        #expect(Configuration.validateAgentProcesses(cjk30)
            == .valid(normalized: cjk30, namesExceedingMacOSLimit: []))
        #expect(Configuration.validateAgentProcesses(cjk32)
            == .valid(normalized: cjk32, namesExceedingMacOSLimit: []))
        #expect(Configuration.validateAgentProcesses(cjk33)
            == .valid(normalized: cjk33, namesExceedingMacOSLimit: [cjk33]))
        #expect(Configuration.validateAgentProcesses(cjk81) == .invalid)
    }

    @Test("process matching stays exact without truncation or prefix fuzziness")
    func exactMatchingWithoutFuzzyFallback() {
        let name32 = String(repeating: "x", count: 32)
        let name33 = name32 + "y"
        let installs = PaneAgents.InstallPaths(home: "/Users/example", homebrew: "/opt/homebrew")

        // 32-byte name matches exact 32-byte process name.
        let exact32 = ForegroundProgram(members: [.init(name: name32)])
        #expect(PaneAgents.isAgent(exact32, configured: name32, installs: installs))

        // 33-byte configured name does NOT fuzzy-match a 32-byte truncated kernel proc_name.
        #expect(!PaneAgents.isAgent(exact32, configured: name33, installs: installs))

        // It still matches an exact script basename from a trusted install path.
        let wrapped = ForegroundProgram(members: [
            .init(name: "node", entryPoint: "/opt/homebrew/bin/\(name33)"),
        ])
        #expect(PaneAgents.isAgent(wrapped, configured: name33, installs: installs))
    }

    @Test("rejecting 81-byte or invalid input preserves prior valid config and warns for 33..80 bytes")
    func validationStatusAndFallbackState() {
        let valid = "my-agent"
        let len33 = String(repeating: "z", count: 33)
        let len81 = String(repeating: "z", count: 81)

        var stored = valid
        let invalid = Configuration.validateAgentProcesses(len81)
        if case .valid(let names, _) = invalid { stored = names }
        #expect(stored == valid)
        #expect(invalid.saveStatusMessage == L10n.text("settings.status.agentProcesses"))

        let withPath = Configuration.validateAgentProcesses("dir/agent")
        if case .valid(let names, _) = withPath { stored = names }
        #expect(stored == valid)
        #expect(withPath.saveStatusMessage == L10n.text("settings.status.agentProcesses"))

        let longValid = Configuration.validateAgentProcesses(len33)
        if case .valid(let names, _) = longValid { stored = names }
        #expect(stored == len33)
        #expect(longValid.saveStatusMessage == L10n.format("settings.status.agentProcessesLong", len33))

        // Process-name fallback records `.unknown`, never a trusted `.blocked` waiting state.
        let fallbackStatus = ProgramStatus(state: .unknown, app: valid)
        #expect(fallbackStatus.state == .unknown && fallbackStatus.state != .blocked)
    }

    @Test("SettingsModel.setAgentProcesses persists 32/33/80-byte names and rejects 81-byte or path input")
    func settingsModelPersistsAndRejectsAgentProcessBoundaries() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let model = SettingsModel(store: store)

        let len32 = String(repeating: "a", count: 32)
        let len33 = String(repeating: "b", count: 33)
        let len80 = String(repeating: "c", count: 80)
        let len81 = String(repeating: "d", count: 81)

        model.setAgentProcesses(len32)
        await model.waitForPendingEdits()
        #expect(model.saveStatus.kind == .saved)
        #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.agentProcesses == len32)

        for longName in [len33, len80] {
            model.setAgentProcesses(longName)
            await model.waitForPendingEdits()
            #expect(model.saveStatus.kind == .adjusted)
            #expect(model.saveStatus.message == L10n.format("settings.status.agentProcessesLong", longName))
            #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.agentProcesses == longName)
        }

        for rejected in [len81, "dir/agent"] {
            model.setAgentProcesses(rejected)
            await model.waitForPendingEdits()
            #expect(model.saveStatus.kind == .adjusted)
            #expect(model.saveStatus.message == L10n.text("settings.status.agentProcesses"))
            #expect(ConfigurationStore(fileURL: file, retryDelay: 60).configuration.agentProcesses == len80)
        }
    }
}
