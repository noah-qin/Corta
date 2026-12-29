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

import SwiftUI

/// Three-step guided onboarding sheet for Corta's zero-residue iOS Simulator
/// CLI and English AI agent instruction blocks.
struct SimulatorOnboardingSheet: View {
    @Bindable var model: SettingsModel
    @Environment(\.dismiss) private var dismiss

    @State private var guide = SimulatorRuleGuide()

    var body: some View {
        VStack(spacing: 0) {
            stepHeader
            Divider()
            ScrollView {
                stepContent
                    .padding(CortaDesign.Spacing.sheet)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if guide.step != .ready && guide.notice.kind == .failed {
                StatusRowView(status: guide.notice, action: nil, maximumLines: nil)
                    .padding(.horizontal, CortaDesign.Spacing.sheet)
            }
            Divider()
            stepFooter.disabled(guide.writing)
        }
        .frame(width: 560, height: 460)
        .interactiveDismissDisabled(guide.writing)
        .onAppear {
            model.refreshSimulatorState()
            if !guide.edited { preselectDetectedAgents() }
        }
        .onDisappear { guide.cancel() }
        .onChange(of: model.aiRuleStatuses) { _, _ in
            if !guide.edited && !guide.writing {
                preselectDetectedAgents()
            }
        }
    }

    private func preselectDetectedAgents() {
        var detected: Set<AIAgentKind> = []
        for agent in AIAgentKind.allCases {
            switch model.aiRuleStatuses[agent] {
            case .notInstalled(directoryExists: true), .outdated:
                detected.insert(agent)
            default:
                break
            }
        }
        guide.selected = detected
    }

    private var stepHeader: some View {
        HStack(spacing: CortaDesign.Spacing.row) {
            Image(systemName: "iphone.badge.play")
                .font(.system(size: 24))
                .foregroundStyle(CortaDesign.Colors.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("simulator.guide.title"))
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.format(
                    "simulator.guide.stepCounter", guide.step.rawValue + 1, SimulatorRuleGuide.Step.allCases.count))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(SimulatorRuleGuide.Step.allCases, id: \.self) { item in
                    Capsule()
                        .fill(item.rawValue <= guide.step.rawValue ? Color.accentColor : Color.primary.opacity(0.15))
                        .frame(width: item == guide.step ? 22 : 8, height: 6)
                }
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.sheet)
        .padding(.vertical, CortaDesign.Spacing.section)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch guide.step {
        case .overview:
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("simulator.guide.overviewTitle"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.text("simulator.guide.overviewBody"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    bullet(
                        symbol: "shippingbox",
                        title: L10n.text("simulator.guide.bulletBundledTitle"),
                        detail: L10n.text("simulator.guide.bulletBundledDetail"))
                    bullet(
                        symbol: "lock.shield",
                        title: L10n.text("simulator.guide.bulletPrivateTitle"),
                        detail: L10n.text("simulator.guide.bulletPrivateDetail"))
                    bullet(
                        symbol: "trash",
                        title: L10n.text("simulator.guide.bulletCleanTitle"),
                        detail: L10n.text("simulator.guide.bulletCleanDetail"))
                }
                .padding(.top, CortaDesign.Spacing.tight)

                if model.simulatorReady {
                    Label(L10n.text("simulator.guide.cliEnabled"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .padding(.top, CortaDesign.Spacing.item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .aiRules:
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
                Text(L10n.text("simulator.guide.aiRulesTitle"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.text("simulator.guide.aiRulesBody"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AIAgentKind.allCases) { agent in
                        let status = model.aiRuleStatuses[agent] ?? .notInstalled(directoryExists: false)
                        let disabled = status == .malformed || {
                            if case .unreadable = status { return true }
                            return false
                        }()
                        Toggle(isOn: Binding(
                            get: { guide.selected.contains(agent) },
                            set: { checked in
                                guide.edited = true
                                if checked { guide.selected.insert(agent) } else { guide.selected.remove(agent) }
                            })) {
                            HStack(spacing: CortaDesign.Spacing.item) {
                                Text(verbatim: agent.displayName)
                                    .font(.system(size: 13, weight: .medium))
                                Text(verbatim: "~/" + agent.relativeFilePath)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                agentBadge(status)
                            }
                        }
                        .disabled(guide.writing || guide.completed.contains(agent) || model.isCheckingAIRules
                            || (disabled && !guide.selected.contains(agent)))
                    }
                }
                .padding(10)
                .background(
                    CortaDesign.Colors.surfaceFill,
                    in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                        .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5)
                }

                Text(L10n.text("simulator.guide.promptPreviewLabel"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    Text(verbatim: AIRulesManager.managedBlock)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 130)
                .background(
                    CortaDesign.Colors.surfaceFill,
                    in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                        .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .ready:
            VStack(alignment: .leading, spacing: 14) {
                if model.simulatorReady && guide.skipped {
                    Label(L10n.text("simulator.guide.cliEnabled"), systemImage: "terminal")
                } else if model.simulatorReady {
                    Label(L10n.text("simulator.guide.readyTitle"), systemImage: "checkmark.seal.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                } else {
                    Label(L10n.text("simulator.guide.unavailable"), systemImage: "exclamationmark.triangle")
                }
                ForEach(guide.summary, id: \.self) { line in
                    Text(verbatim: line).font(.callout).textSelection(.enabled)
                }

                Text(L10n.text("simulator.guide.readyBody"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                Text(verbatim: L10n.format("simulator.guide.paneAccess",
                    L10n.text("menu.shell"), L10n.text("menu.terminalState"), L10n.text("privacy.simulator")))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Self.examples, id: \.command) { example in
                    commandRow(example)
                }

                Text(L10n.text("simulator.guide.readyNote"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, CortaDesign.Spacing.tight)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension SimulatorOnboardingSheet {
    private func bullet(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(CortaDesign.Colors.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func agentBadge(_ status: AIRuleStatus) -> some View {
        switch status {
        case .notInstalled(let directoryExists):
            Text(directoryExists
                ? L10n.text("simulator.aiRules.statusDetected")
                : L10n.text("simulator.aiRules.statusNotFound"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        case .installed:
            Text(L10n.text("simulator.aiRules.statusInstalled"))
                .font(.system(size: 10))
                .foregroundStyle(.green)
        case .outdated:
            Text(L10n.text("simulator.aiRules.statusOutdated"))
                .font(.system(size: 10))
                .foregroundStyle(.orange)
        case .malformed:
            Text(L10n.text("simulator.aiRules.statusMalformed"))
                .font(.system(size: 10))
                .foregroundStyle(.red)
        case .unreadable:
            Text(L10n.text("simulator.aiRules.statusUnreadable"))
                .font(.system(size: 10))
                .foregroundStyle(.red)
        }
    }

    // The guide only displays fixed examples, never commands from terminal history.
    static func copyButton(for command: String, action: @escaping () -> Void) -> CortaContentIconButton {
        CortaContentIconButton(
            symbol: "doc.on.doc",
            help: L10n.text("simulator.guide.copyCommand") + " · " + command,
            iconSize: 10.5,
            action: action)
    }

    struct Example {
        let command: String
        let permissions: [SimulatorAuthorization.Purpose]
    }

    static let examples = [
        Example(command: "corta sim list --json", permissions: []),
        Example(command: "corta sim run --udid <id> --app <path> --json", permissions: [.input, .install]),
        Example(command: "corta sim status --udid <id> --json", permissions: []),
        Example(command: "corta sim screenshot --udid <id> --json", permissions: [.capture]),
        Example(command: "corta sim record start --udid <id>", permissions: [.capture]),
        Example(command: "corta sim record stop --udid <id>", permissions: [.capture]),
    ]

    private func commandRow(_ example: Example) -> some View {
        let command = example.command
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                Text(verbatim: example.permissions.isEmpty
                    ? L10n.text("simulator.guide.noExtraAccess")
                    : example.permissions.map { $0.title }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Self.copyButton(for: command) {
                AppPasteboard.clipboard.clearContents()
                AppPasteboard.clipboard.setString(command, forType: .string)
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.row)
        .padding(.vertical, CortaDesign.Spacing.item)
        .background(
            CortaDesign.Colors.surfaceFill,
            in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5)
        }
    }

    private func applyRules() {
        guard !model.isCheckingAIRules,
            let operation = guide.begin(ready: model.refreshSimulatorAvailability())
        else { return }
        let targets = AIAgentKind.allCases.filter { guide.selected.contains($0) }
        model.installOrUpdateAIRules(targets, operation: operation) { result in
            guide.finish(result, for: operation, ready: model.simulatorReady)
        }
    }

    private var stepFooter: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if guide.step != .overview {
                    Button(L10n.text("simulator.guide.back")) {
                        guide.back()
                    }
                    .cortaSecondaryGlassButton()
                } else {
                    Button(L10n.text("common.close")) {
                        dismiss()
                    }
                    .cortaSecondaryGlassButton()
                    .keyboardShortcut(.cancelAction)
                }
                Spacer()
                switch guide.step {
                case .overview:
                    if model.simulatorReady {
                        Button(L10n.text("simulator.guide.next")) {
                            guide.advance(ready: model.refreshSimulatorAvailability())
                        }
                        .cortaPrimaryGlassButton()
                    } else {
                        Button(L10n.text("simulator.guide.enableNow")) {
                            guide.advance(ready: model.setSimulatorCLI(true))
                        }
                        .cortaPrimaryGlassButton()
                    }
                case .aiRules:
                    if guide.writing { ProgressView().controlSize(.small) }
                    Button(L10n.text("simulator.guide.skip")) {
                        guide.skip(ready: model.refreshSimulatorAvailability())
                    }
                    .cortaSecondaryGlassButton()
                    let applyTitle = L10n.text("simulator.guide.applyAndContinue")
                    Button("\(applyTitle) (\(guide.selected.count))", action: applyRules)
                        .cortaPrimaryGlassButton()
                        .disabled(guide.selected.isEmpty || model.isCheckingAIRules || !model.simulatorReady)
                case .ready:
                    Button(L10n.text("simulator.guide.done")) {
                        dismiss()
                    }
                    .cortaPrimaryGlassButton()
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.sheet)
        .padding(.vertical, CortaDesign.Spacing.row)
    }
}
