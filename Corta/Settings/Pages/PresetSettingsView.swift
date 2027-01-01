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

struct PresetSettingsView: View {
    @Bindable var model: SettingsModel
    @State private var editor: PresetDraft?
    @State private var removing: String?

    var body: some View {
        SettingsPage {
            SettingsSection {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: CortaDesign.Spacing.section) {
                        Text(L10n.text("ui.presets.help"))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        sshButton.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("ui.presets.help"))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        sshButton
                    }
                }
                Button {
                    NSApp.sendAction(TerminalCommand.manageEnvironments.action, to: nil, from: nil)
                } label: {
                    Label(TerminalCommand.manageEnvironments.title, systemImage: "server.rack")
                }
                .buttonStyle(.borderless)
                .settingTarget(.serverEnvironments)
            }
            SettingsSection(
                L10n.text("ui.presets.title"),
                summary: L10n.text("ui.sftp.authHelp"),
                action: model.presets.isEmpty ? nil : SettingsSectionAction(
                    title: L10n.text("settings.action.new"),
                    symbol: "plus.circle",
                    identifier: "presets-settings-new",
                    handler: { editor = PresetDraft(preset: Preset(name: ""), originalName: nil) }
                )
            ) {
                if model.presets.isEmpty {
                    VStack(spacing: CortaDesign.Spacing.row) {
                        Image(systemName: "terminal").font(.system(size: 30)).foregroundStyle(.secondary)
                        Text(L10n.text("ui.presets.empty")).foregroundStyle(.secondary)
                        Button {
                            editor = PresetDraft(preset: Preset(name: ""), originalName: nil)
                        } label: {
                            Label(L10n.text("ui.presets.add"), systemImage: "plus")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("presets-settings-new")
                    }.frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                ForEach(model.presets, id: \.name) { preset in
                    HStack {
                        VStack(alignment: .leading, spacing: CortaDesign.Spacing.tight) {
                            Text(preset.name).fontWeight(.medium)
                            Text(AppDelegate.summary(of: preset))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button(L10n.text("ui.presets.open")) {
                            (NSApp.delegate as? AppDelegate)?.launchPreset(preset, inNewWindow: true)
                        }
                        .buttonStyle(.borderless)
                        Menu {
                            Button(L10n.text("ui.presets.edit")) {
                                editor = PresetDraft(preset: preset, originalName: preset.name)
                            }
                            Button(L10n.text("ui.presets.remove"), role: .destructive) { removing = preset.name }
                        } label: {
                            Image(systemName: "ellipsis.circle").cortaIconTarget()
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(L10n.format("settings.presets.actions", preset.name))
                    }
                }
            }
            .settingTarget(.preset)
        }
        .sheet(item: $editor) { draft in PresetEditor(model: model, draft: draft) }
        .alert(
            L10n.text("ui.presets.remove"),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button(L10n.text("common.cancel"), role: .cancel) { removing = nil }
            Button(L10n.text("ui.presets.remove"), role: .destructive) {
                if let removing { model.removePreset(removing) }
                removing = nil
            }
        } message: {
            Text(L10n.text("ui.presets.removeHelp"))
        }
    }

    private var sshButton: some View {
        Button {
            RemoteConnectController.shared.show(.ssh, sender: nil)
        } label: {
            Label(L10n.text("ui.ssh.title"), systemImage: "network")
        }
        .buttonStyle(.borderless)
        .settingTarget(.ssh)
    }
}

private struct PresetDraft: Identifiable {
    let id = UUID()
    let preset: Preset
    let originalName: String?
}

private struct PresetEditor: View {
    let model: SettingsModel
    let draft: PresetDraft
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var shell: String
    @State private var directory: String
    @State private var arguments: String
    @State private var environment: String
    @State private var error: String?
    @State private var pendingSave: Preset?

    init(model: SettingsModel, draft: PresetDraft) {
        self.model = model
        self.draft = draft
        _name = State(initialValue: draft.preset.name)
        _shell = State(initialValue: draft.preset.shell ?? "")
        _directory = State(initialValue: draft.preset.directory ?? "")
        _arguments = State(initialValue: draft.preset.arguments.joined(separator: " "))
        _environment = State(
            initialValue: draft.preset.environment.keys.sorted().map {
                "\($0)=\(draft.preset.environment[$0] ?? "")"
            }
            .joined(separator: "\n"))
    }
    var body: some View {
        let preset = validatedPreset
        VStack(spacing: 0) {
            HStack {
                Text(L10n.text(draft.originalName == nil ? "ui.presets.new" : "ui.presets.edit"))
                    .font(.title2.bold())
                Spacer()
            }.padding(CortaDesign.Spacing.sheet)
            SettingsPage(horizontalInset: CortaDesign.Spacing.sheet) {
                SettingsSection(L10n.text("settings.presets.basics")) {
                    LabeledContent(L10n.text("ui.presets.name")) {
                        TextField(L10n.text("ui.presets.name"), text: $name).labelsHidden().frame(width: 260)
                    }
                    LabeledContent(L10n.text("ui.presets.shell")) {
                        TextField(L10n.text("ui.presets.shell"), text: $shell).labelsHidden().frame(width: 260)
                    }
                    LabeledContent(L10n.text("ui.presets.directory")) {
                        TextField(L10n.text("ui.presets.directory"), text: $directory).labelsHidden().frame(width: 260)
                    }
                }
                SettingsSection(
                    L10n.text("settings.presets.launch"), summary: L10n.text("ui.presets.formatHelp")
                ) {
                    LabeledContent(L10n.text("ui.presets.arguments")) {
                        TextField(L10n.text("ui.presets.arguments"), text: $arguments).labelsHidden().frame(width: 260)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.text("ui.presets.environment"))
                        TextEditor(text: $environment).font(.system(.callout, design: .monospaced))
                            .frame(height: 100).padding(6)
                            .background(Color(nsColor: .textBackgroundColor),
                                in: .rect(cornerRadius: CortaDesign.Radius.control))
                            .accessibilityLabel(L10n.text("ui.presets.environment"))
                    }
                }
            }
            Divider()
            HStack {
                if let problem = preset == nil && !name.isEmpty ? L10n.text("ui.presets.invalid") : error {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(L10n.text("common.cancel")) {
                    pendingSave = nil
                    dismiss()
                }
                .cortaSecondaryGlassButton()
                .keyboardShortcut(.cancelAction)
                Button(L10n.text("ui.common.save")) {
                    // A default button can keep an earlier action while it stays enabled.
                    guard pendingSave == nil, let current = validatedPreset,
                        draft.originalName == nil || current != draft.preset else { return }
                    error = nil
                    pendingSave = current
                }
                    .disabled(pendingSave != nil || preset == nil ||
                        (draft.originalName != nil && draft.preset == preset))
                    .keyboardShortcut(.defaultAction)
                    .cortaPrimaryGlassButton()
            }
            .padding(.horizontal, CortaDesign.Spacing.sheet)
            .padding(.vertical, CortaDesign.Spacing.section)
        }
        .frame(width: 600, height: 600)
        .onChange(of: preset) { _, _ in
            pendingSave = nil
            error = nil
        }
        .task(id: pendingSave) {
            guard let candidate = pendingSave else { return }
            let problem = await candidate.shellAccessError()
            guard !Task.isCancelled, pendingSave == candidate else { return }
            pendingSave = nil
            guard validatedPreset == candidate else { return }
            if let problem {
                error = L10n.text("ui.presets.shell") + " · " + problem.localizedDescription
                return
            }
            save(candidate)
        }
    }

    private var validatedPreset: Preset? {
        guard let preset = Preset.edited(
            name: name, shell: shell, directory: directory, arguments: arguments, environment: environment),
            !model.presets.contains(where: { $0.name == preset.name && $0.name != draft.originalName })
        else { return nil }
        return preset
    }

    private func save(_ preset: Preset) {
        switch model.savePreset(preset, replacing: draft.originalName) {
        case .saved: dismiss()
        case .invalid: error = L10n.text("ui.presets.invalid")
        case .writeFailed(let message): error = message
        }
    }
}

extension Preset {
    /// Check only on explicit editor saves. Reading a configuration should
    /// neither touch a mounted volume nor discard an offline preset.
    nonisolated func shellAccessError() async -> POSIXError? {
        guard let shell else { return nil }
        let code: Int32 = await withCheckedContinuation { continuation in
            PathProbe.run {
                let result = PathProbe.answer(timeout: .seconds(2)) { () -> Int32 in
                    var info = stat()
                    guard stat(shell, &info) == 0 else { return errno }
                    guard (info.st_mode & S_IFMT) == S_IFREG else { return EACCES }
                    return access(shell, X_OK) == 0 ? 0 : errno
                }
                continuation.resume(returning: result ?? ETIMEDOUT)
            }
        }
        return code == 0 ? nil : POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
