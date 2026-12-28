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

struct SimulatorSettingsView: View {
    @Bindable var model: SettingsModel

    @State private var showOnboarding = false
    @State private var showPromptPreview = false
    @State private var showDisableAlert = false
    @State private var showRemovalAlert = false

    private var ruleFiles: String {
        AIAgentKind.allCases.compactMap { agent in
            switch model.aiRuleStatuses[agent] {
            case .installed, .outdated: return "~/" + agent.relativeFilePath
            default: return nil
            }
        }.joined(separator: "\n")
    }

    private func permission(_ setting: Setting, _ path: WritableKeyPath<Configuration, Bool>) -> some View {
        Toggle(L10n.text(setting.details.title), isOn: Binding(
            get: { model.configuration[keyPath: path] },
            set: { model.set(path, $0) }))
            .settingTarget(setting)
    }

    var body: some View {
        SettingsPage {
            SettingsSection(L10n.text("simulator.settings.android.profile")) {
                Picker(L10n.text("simulator.settings.android.profile"), selection: Binding(
                    get: { model.configuration.androidPerformance },
                    set: { model.set(\.androidPerformance, $0) })
                ) {
                    Text(L10n.text("simulator.settings.android.standard")).tag(AndroidPerformance.standard)
                    Text(L10n.text("simulator.settings.android.compact")).tag(AndroidPerformance.compact)
                    Text(L10n.text("simulator.settings.android.powerSaver")).tag(AndroidPerformance.powerSaver)
                }
                .labelsHidden()
                .accessibilityIdentifier("android-performance")
                .settingTarget(.androidPerformance)
                Text(L10n.text("simulator.settings.android.detail"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            SettingsSection(L10n.text("simulator.settings.section.cli")) {
                Toggle(
                    L10n.text("simulator.settings.enable"),
                    isOn: Binding(
                        get: { model.configuration.simulatorCLI },
                        set: { newValue in
                            if newValue {
                                if model.setSimulatorCLI(true), !model.hasAnyInstalledAIRule {
                                    showOnboarding = true
                                }
                            } else if model.hasAnyInstalledAIRule {
                                showDisableAlert = true
                            } else {
                                model.setSimulatorCLI(false)
                            }
                        })
                )
                .disabled(model.isCheckingAIRules)
                .accessibilityIdentifier("simulator-cli-toggle")
                .help(L10n.text("simulator.settings.enableHelp"))
                .settingTarget(.simulatorCLI)

                Text(L10n.text("simulator.settings.permissionsHelp"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Group {
                    permission(.simulatorCLICapture, \.simulatorCLICapture)
                    permission(.simulatorCLIInput, \.simulatorCLIInput)
                    permission(.simulatorCLIInstall, \.simulatorCLIInstall)
                    permission(.simulatorCLIShutdown, \.simulatorCLIShutdown)
                }
                .disabled(!model.configuration.simulatorCLI)

                LabeledContent(L10n.text("simulator.settings.socketStatus")) {
                    HStack(spacing: CortaDesign.Spacing.tight) {
                        CortaStatusDot(state: model.simulatorSocketRunning ? .running : .idle)
                        Text(model.simulatorSocketRunning
                            ? L10n.text("simulator.settings.listening")
                            : L10n.text("simulator.settings.stopped"))
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent(L10n.text("simulator.settings.cliLocation")) {
                    HStack(spacing: CortaDesign.Spacing.item) {
                        Text(model.simulatorCLIBundled
                            ? L10n.text("simulator.settings.cliBundled")
                            : L10n.text("simulator.settings.cliMissing"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Button(L10n.text("simulator.settings.openGuide")) {
                            showOnboarding = true
                        }
                        .cortaSecondaryGlassButton()
                        .controlSize(.small)
                    }
                }

                Text(L10n.text("simulator.settings.zeroResidueNote"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            SettingsSection(L10n.text("simulator.settings.section.aiRules")) {
                ForEach(AIAgentKind.allCases) { agent in
                    agentRow(agent)
                }
                .settingTarget(.aiRules)

                DisclosureGroup(L10n.text("simulator.aiRules.preview"), isExpanded: $showPromptPreview) {
                    ScrollView {
                        Text(verbatim: AIRulesManager.managedBlock)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(maxHeight: 200)
                    .background(
                        CortaDesign.Colors.surfaceFill,
                        in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)
                            .strokeBorder(CortaDesign.Colors.surfaceBorder, lineWidth: 0.5)
                    }
                    .padding(.top, CortaDesign.Spacing.tight)
                }

                if model.aiRulesNotice.kind != .none {
                    StatusRowView(status: model.aiRulesNotice, action: nil, maximumLines: nil)
                }

                GlassEffectContainer(spacing: CortaDesign.Spacing.item) {
                    HStack {
                        Button(L10n.text("simulator.aiRules.refresh")) {
                            model.refreshSimulatorState()
                        }
                        .cortaSecondaryGlassButton()
                        .controlSize(.small)
                        .disabled(model.isCheckingAIRules)

                        Spacer()

                        Button(L10n.text("simulator.aiRules.removeAll"), role: .destructive) {
                            showRemovalAlert = true
                        }
                        .cortaSecondaryGlassButton()
                        .controlSize(.small)
                        .disabled(model.isCheckingAIRules || ruleFiles.isEmpty)
                    }
                }
            }
        }
        .onAppear {
            model.refreshSimulatorState()
        }
        .sheet(isPresented: $showOnboarding) {
            SimulatorOnboardingSheet(model: model)
        }
        .alert(L10n.text("simulator.aiRules.removeAll"), isPresented: $showRemovalAlert) {
            Button(L10n.text("settings.action.remove"), role: .destructive) { model.removeAllAIRules() }
            Button(L10n.text("common.cancel"), role: .cancel) {}
        } message: {
            Text(verbatim: ruleFiles)
        }
        .alert(L10n.text("simulator.disable.title"), isPresented: $showDisableAlert) {
            Button(L10n.text("simulator.disable.andRemoveRules"), role: .destructive) {
                if model.setSimulatorCLI(false) { model.removeAllAIRules() }
            }
            Button(L10n.text("simulator.disable.only")) {
                model.setSimulatorCLI(false)
            }
            Button(L10n.text("common.cancel"), role: .cancel) {}
        } message: {
            Text([L10n.text("simulator.disable.message"), ruleFiles]
                .filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
    }

    private func agentRow(_ agent: AIAgentKind) -> some View {
        let status = model.aiRuleStatuses[agent] ?? .notInstalled(directoryExists: false)
        return LabeledContent {
            HStack(spacing: CortaDesign.Spacing.item) {
                statusLabel(status)
                actionButtons(agent: agent, status: status)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: agent.displayName)
                Text(verbatim: "~/" + agent.relativeFilePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func statusLabel(_ status: AIRuleStatus) -> some View {
        switch status {
        case .notInstalled(let directoryExists):
            Text(directoryExists
                ? L10n.text("simulator.aiRules.statusDetected")
                : L10n.text("simulator.aiRules.statusNotFound"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .installed:
            Text(L10n.text("simulator.aiRules.statusInstalled"))
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .outdated:
            Text(L10n.text("simulator.aiRules.statusOutdated"))
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        case .malformed:
            Text(L10n.text("simulator.aiRules.statusMalformed"))
                .font(.system(size: 11))
                .foregroundStyle(.red)
        case .unreadable:
            Text(L10n.text("simulator.aiRules.statusUnreadable"))
                .font(.system(size: 11))
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private func actionButtons(agent: AIAgentKind, status: AIRuleStatus) -> some View {
        switch status {
        case .notInstalled:
            Button(L10n.text("simulator.aiRules.write")) {
                model.installOrUpdateAIRules([agent])
            }
            .accessibilityLabel(L10n.text("simulator.aiRules.write") + " " + agent.displayName)
            .cortaSecondaryGlassButton()
            .controlSize(.small)
            .disabled(model.isCheckingAIRules)
        case .installed:
            Button(L10n.text("settings.action.remove"), role: .destructive) {
                model.removeAIRule(agent)
            }
            .accessibilityLabel(L10n.text("settings.action.remove") + " " + agent.displayName)
            .cortaSecondaryGlassButton()
            .controlSize(.small)
            .disabled(model.isCheckingAIRules)
        case .outdated:
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button(L10n.text("settings.action.update")) {
                        model.installOrUpdateAIRules([agent])
                    }
                    .accessibilityLabel(L10n.text("settings.action.update") + " " + agent.displayName)
                    .cortaSecondaryGlassButton()
                    .controlSize(.small)
                    .disabled(model.isCheckingAIRules)
                    Button(L10n.text("settings.action.remove"), role: .destructive) {
                        model.removeAIRule(agent)
                    }
                    .accessibilityLabel(L10n.text("settings.action.remove") + " " + agent.displayName)
                    .cortaSecondaryGlassButton()
                    .controlSize(.small)
                    .disabled(model.isCheckingAIRules)
                }
            }
        case .malformed, .unreadable:
            EmptyView()
        }
    }
}
