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

extension SettingsView {
    // MARK: - Shortcuts

    /// Every command's key, in the menu order; written as `bind.` keys.
    var shortcutsPage: some View {
        let shortcutSearch = navigation.shortcutSearch
        let matches = SettingsSearch.commands(matching: shortcutSearch)
        return SettingsPage {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(
                    L10n.text("settings.shortcuts.search"),
                    text: Binding(get: { navigation.shortcutSearch }, set: { navigation.editFilter($0) }))
                    .textFieldStyle(.plain).accessibilityIdentifier("shortcuts-search")
                    .onKeyPress(.escape) {
                        guard !WorkspaceKeys.isComposing(NSApp.keyWindow?.firstResponder),
                              !shortcutSearch.isEmpty else { return .ignored }
                        navigation.editFilter("")
                        return .handled
                    }
                if !shortcutSearch.isEmpty {
                    Button {
                        navigation.editFilter("")
                    } label: {
                        Image(systemName: "xmark.circle.fill").cortaIconTarget()
                    }
                    .buttonStyle(.plain).accessibilityLabel(L10n.text("settings.search.clear"))
                }
            }
            // The sidebar's search field, at page width.
            .padding(.horizontal, 10).frame(height: 30).background(Color.primary.opacity(0.055), in: .capsule)
            ForEach(CommandCategory.allCases, id: \.self) { category in
                let commands = matches.filter { $0.category == category }.sorted { $0.paletteRank < $1.paletteRank }
                if !commands.isEmpty {
                    SettingsSection(category.title) {
                        ForEach(commands, id: \.self) { command in
                            LabeledContent(command.title) {
                                HStack(spacing: 6) {
                                    if let sequence = model.keybindings.sequences[command] {
                                        Text(sequence.displayText).font(.caption).foregroundStyle(.secondary)
                                    }
                                    ShortcutRecorder(
                                        commandTitle: command.title,
                                        value: model.keybindings[command],
                                        onChange: { model.setShortcut($0, for: command) })
                                    // Only where there is something to restore; the
                                    // slot stays, so the recorders line up.
                                    let isDefault =
                                        !model.keybindings.hasOverride(command)
                                        || model.keybindings[command] == command.defaultShortcut
                                    Button {
                                        model.resetShortcut(command)
                                    } label: {
                                        Image(systemName: "arrow.counterclockwise").cortaIconTarget()
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L10n.text("ui.shortcut.reset"))
                                    .accessibilityLabel(L10n.text("ui.shortcut.reset") + " · " + command.title)
                                    .opacity(isDefault ? 0 : 1)
                                    .disabled(isDefault)
                                    .accessibilityHidden(isDefault)
                                }
                            }
                            .searchTarget(.command(command))
                        }
                    }
                }
            }
            if matches.isEmpty {
                ContentUnavailableView.search(text: shortcutSearch)
            }
        }
    }

    var languageSection: some View {
        SettingsSection(summary: model.configuration.appLanguage == L10n.language
            ? "" : L10n.text("settings.help.appLanguage")) {
            Picker(L10n.text("settings.label.appLanguage"), selection: bind(\.appLanguage)) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.displayName).tag(language)
                }
            }
            .accessibilityIdentifier("app-language")
            .help(L10n.text("settings.help.appLanguage"))
            .settingTarget(.appLanguage)
        }
    }

    var windowSection: some View {
        SettingsSection(L10n.text("settings.section.window")) {
            LabeledContent(L10n.text("settings.label.newWindow")) {
                HStack(spacing: 6) {
                    SettingsNumberField(
                        model, label: "settings.label.columns", width: 54, range: Configuration.columnsRange,
                        value: model.columns, set: model.setColumns)
                    Text(verbatim: "×").foregroundStyle(.secondary)
                    SettingsNumberField(
                        model, label: "settings.label.rows", width: 54, range: Configuration.rowsRange,
                        value: model.rows, set: model.setRows)
                }
            }
            .help(L10n.text("settings.help.newWindow"))
            .settingTarget(.columns)
            Toggle(
                L10n.text("settings.label.restoreWindows"),
                isOn: bind(\.restoreWindows))
            .settingTarget(.restoreWindows)
            Toggle(
                L10n.text("settings.label.restoreSSHDestinations"),
                isOn: bind(\.restoreSSHDestinations))
            .help(L10n.text("settings.help.restoreSSHDestinations"))
            .disabled(!model.restoreWindows)
            .settingTarget(.restoreSSHDestinations)
        }
    }

    var notificationsSection: some View {
        SettingsSection(L10n.text("settings.section.notificationsAndAgents")) {
            Toggle(
                L10n.text("settings.label.notifyOnLongTasks"),
                isOn: bind(\.notifyOnLongTask)
            )
            .help(L10n.text("settings.help.notifyOnLongTasks"))
            .settingTarget(.notifyOnLongTask)
            if model.notificationPermissionNotice.kind != .none {
                StatusRowView(
                    status: model.notificationPermissionNotice,
                    action: model.openSystemNotificationSettings)
            }
            LabeledContent(L10n.text("settings.label.longerThan")) {
                HStack(spacing: 6) {
                    SettingsNumberField(threshold: model)
                    Text(L10n.text("settings.label.seconds")).foregroundStyle(.secondary)
                }
            }
            .disabled(!model.notifyOnLongTask)
            .settingTarget(.notificationThreshold)
            Toggle(L10n.text("settings.label.notifyFromPrograms"), isOn: bind(\.notifyFromPrograms))
                .accessibilityIdentifier("notify-from-programs")
                .help(L10n.text("settings.help.notifyFromPrograms"))
                .settingTarget(.notifyFromPrograms)
            Toggle(L10n.text("settings.label.agentStatus"), isOn: bind(\.agentStatus))
                .accessibilityIdentifier("agent-status")
                .help(L10n.text("settings.help.agentStatus"))
                .settingTarget(.agentStatus)
            LabeledContent(L10n.text("settings.label.agentProcesses")) {
                AgentProcessesField(model: model).frame(maxWidth: 240)
            }
            .help(L10n.text("settings.help.agentProcesses"))
            .disabled(!model.configuration.agentStatus)
            .settingTarget(.agentProcesses)
        }
    }

    /// Not a setting: disk Corta uses, and a way to give it back.
    var localDataSection: some View {
        LocalDataSection(model: model)
    }

    var historySection: some View {
        SettingsSection(L10n.text("settings.section.history")) {
            Toggle(
                L10n.text("settings.label.directoryHistory"),
                isOn: bind(\.directoryHistory)
            )
            .help(L10n.text("settings.help.directoryHistory"))
            .settingTarget(.directoryHistory)
            LabeledContent(L10n.text("settings.label.directoryHistoryClear")) {
                StatusRowView(
                    status: model.directoryHistoryStatus,
                    action: Self.action(if: model.directoryHistoryStatus.actionTitle != nil) {
                        model.clearDirectoryHistory()
                    })
            }
            .settingTarget(.clearHistory)
            // The hosts the connect dialogs offer under Recent.
            LabeledContent(L10n.text("settings.label.recentHosts")) {
                StatusRowView(
                    status: model.recentHostsStatus,
                    action: Self.action(if: model.recentHostsStatus.actionTitle != nil) {
                        model.clearRecentHosts()
                    })
            }
            .settingTarget(.recentHosts)
        }
    }
}
