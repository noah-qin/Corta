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
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct DesignSystemTests {
    @Test func lightActionAccentIsCalibratedInDisplayP3() throws {
        let appearance = try #require(NSAppearance(named: .aqua))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(named: "AccentColor")?.usingColorSpace(.displayP3)
        }
        let accent = try #require(resolved)
        let components = [accent.redComponent, accent.greenComponent, accent.blueComponent]
        #expect(components.map { Int(($0 * 255).rounded()) } == [0, 110, 237])
    }

    @Test func onlyThePrimaryAppKitActionHasAnExplicitAccent() {
        let create = NSButton()
        let cancel = NSButton()
        create.applyCortaGlass(primary: true)
        cancel.applyCortaGlass(primary: false)
        #expect(create.bezelStyle == .glass && cancel.bezelStyle == .glass)
        #expect(create.bezelColor == .controlAccentColor)
        #expect(cancel.bezelColor == nil)
    }

    @Test func customInkRespondsToVeryLightAndDarkAccents() {
        let environment = EnvironmentValues()
        #expect(CortaActionInk(fill: .yellow).resolve(in: environment) == .black)
        #expect(CortaActionInk(fill: .black).resolve(in: environment) == .white)
    }

    @Test func inputValidationLeavesKeyExistenceToSubmission() {
        let fields = SSHTargetFields(host: "example.test", identityFile: "/tmp/\(UUID())/missing")
        #expect(fields.inputProblem == nil)
        #expect(fields.target == .failure(.identityFileMissing))
    }

    @Test func iconTargetExpandsSmallGlyphsWithoutShrinkingLargeContent() {
        for size in [12.0, 32.0] {
            let host = NSHostingView(rootView: Color.clear.frame(width: size, height: size).cortaIconTarget())
            #expect(host.fittingSize.width >= max(28, size))
            #expect(host.fittingSize.height >= max(28, size))
        }
    }

    @Test func simulatorRulesRequireFreshSuccessfulReadbackForEveryTarget() {
        let partial = SimulatorRuleResult(
            targets: [.codex, .claudeCode, .geminiCLI], failures: [.claudeCode: "denied"],
            statuses: [.codex: .installed, .claudeCode: .installed, .geminiCLI: .outdated])
        #expect(!partial.succeeded)
        #expect(partial.completed == [.codex])
        #expect(partial.notice.kind == .failed)
        #expect(partial.notice.message.contains("denied"))
        #expect(partial.notice.message.contains(AIAgentKind.geminiCLI.displayName))
        #expect(!SimulatorRuleResult.timeout.succeeded)
        #expect(SimulatorRuleResult.timeout.completed.isEmpty)
        let retry = SimulatorRuleResult(
            targets: [.claudeCode, .geminiCLI], failures: [:],
            statuses: [.claudeCode: .installed, .geminiCLI: .installed])
        #expect(retry.succeeded)
    }

    @Test func remoteDraftFeedbackMatchesInvalidHostPortAndDirectory() {
        var draft = RemoteProjectModel.Draft()
        #expect(draft.validationMessage != nil)
        draft.fields.host = "example.test"
        draft.directory = "relative"
        #expect(draft.validationMessage == L10n.text("project.invalidDirectory"))
        draft.directory = "/srv/example"
        draft.fields.port = "65536"
        #expect(draft.validationMessage == L10n.text("ui.connect.problem.port"))
        draft.fields.port = "2222"
        #expect(draft.validationMessage == nil)
    }

    @Test func resettingHistoryFiltersRestoresEveryScope() {
        let model = CommandHistoryModel()
        model.query = "missing"
        model.directoryOnly = true
        model.projectOnly = true
        model.exitFilter = .failed
        model.hostScope = .host("example.test")
        model.resetFilters()
        #expect(model.query.isEmpty && !model.directoryOnly && !model.projectOnly)
        #expect(model.exitFilter == .any && model.hostScope == .any)
    }

    @Test func filePromptsRejectEmptyAndTraversalNamesBeforeSubmission() {
        for name in ["", "  ", ".", "..", " .. ", "new/file", "a\0b"] {
            #expect(!SFTPBrowserModel.validPromptName(name))
        }
        #expect(SFTPBrowserModel.validPromptName(".env"))
        #expect(SFTPBrowserModel.validPromptName("新文件 2"))
    }
}
