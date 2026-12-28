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

struct RemoteProjectsView: View {
    @Bindable var model: RemoteProjectModel
    let confirm: (RemoteProjectModel.Operation) -> Void

    @State private var advanced = false

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            if model.activity == .loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.snapshot == nil {
                empty(L10n.text("project.unavailable"), icon: "exclamationmark.triangle")
            } else if model.selection == nil {
                if model.choices.isEmpty {
                    empty(L10n.text(model.layouts.isWritable ? "project.empty" : "workspace.readOnly"),
                          icon: "square.grid.2x2")
                } else {
                    Text(L10n.text("project.stale")).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.canEdit, model.showingCopies, let copies = model.copies {
                RemoteProjectCopiesView(draft: model.draft, copies: copies)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let record = model.selected, model.canEdit {
                            if model.editingTarget {
                                destination
                                local(record)
                                association
                            } else if let saved = model.saved {
                                overview(saved)
                            }
                            Divider()
                            review
                        } else {
                            if let record = model.selected {
                                local(record)
                                Text(L10n.text("workspace.readOnly"))
                            } else if let saved = model.saved {
                                orphan(saved)
                            } else {
                                Text(L10n.text("project.stale"))
                            }
                            association
                            feedback
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                if model.canEdit {
                    Divider()
                    actions.padding(.horizontal, 20).padding(.vertical, 14)
                }
            }
        }
        .onChange(of: model.selection) { advanced = false }
        .onChange(of: model.editingTarget) {
            advanced = !model.draft.fields.user.isEmpty || !model.draft.fields.port.isEmpty
        }
        .accessibilityIdentifier("project.panel")
    }

    private var header: some View {
        HStack(spacing: 12) {
            if model.canEdit && model.showingCopies {
                Button { model.showingCopies = false } label: {
                    Label(L10n.text("settings.toolbar.back"), systemImage: "chevron.left").labelStyle(.iconOnly)
                }.cortaSecondaryGlassButton()
                Text(L10n.text("project.copies")).font(.headline)
                Spacer()
                check.cortaSecondaryGlassButton()
            } else {
                workspacePicker
            }
        }
    }

    private var workspacePicker: some View {
        HStack(spacing: 12) {
            if !model.choices.isEmpty {
                Picker(L10n.text("workspace.name"), selection: Binding(
                    get: { model.selection }, set: { model.select($0) }
                )) {
                    if model.selected == nil && model.saved == nil {
                        Text(L10n.text("workspace.savedLayouts")).tag(model.selection)
                    }
                    ForEach(model.choices) { choice in Text(verbatim: choice.title).tag(Optional(choice.id)) }
                }
                .lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("project.workspace")
                .disabled(model.hasChanges || model.activity == .saving || model.activity == .loading)
            } else {
                Text(L10n.text("workspace.savedLayouts")).font(.headline)
            }
            Spacer(minLength: 0)
            if model.activity != nil && model.activity != .loading { ProgressView().controlSize(.small) }
            Button { model.load() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .cortaSecondaryGlassButton()
            .accessibilityLabel(L10n.text("project.reload")).help(L10n.text("project.reload"))
            .accessibilityIdentifier("project.reload")
            .disabled(model.activity != nil)
        }
    }

    private func empty(_ title: String, icon: String) -> some View {
        CortaEmptyState(symbol: icon, message: title) {
            if model.layouts.isWritable, model.snapshot != nil {
                Button(L10n.text("workspace.newAction")) {
                    (NSApp.delegate as? AppDelegate)?.newWorkspace(nil)
                }
                .buttonStyle(.borderless).fontWeight(.semibold)
            }
        }
    }

    private func local(_ record: Workspace) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                if record.startPaths.isEmpty { Text(L10n.text("workspace.noDirectory")) }
                ForEach(record.startPaths, id: \.self) { path in
                    Text(verbatim: path).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityLabel(L10n.text("project.local") + ", " + path)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        } label: {
            Label(L10n.text("project.local"), systemImage: "desktopcomputer")
        }
        .id(record.id)
        .accessibilityIdentifier("project.local")
    }

    private func overview(_ project: RemoteProject) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "network").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: project.target.displayName).font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                    Text(verbatim: project.directory).font(.callout.monospaced())
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 2)
                Button(L10n.text("menu.edit")) { model.editingTarget = true }
                    .buttonStyle(.borderless).accessibilityIdentifier("project.edit")
                Menu {
                    Button(L10n.text("project.removeAction"), role: .destructive) { confirm(.remove) }
                        .accessibilityIdentifier("project.remove")
                } label: {
                    Image(systemName: "ellipsis.circle").cortaIconTarget()
                }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(L10n.text("ui.common.more"))
            }
            .disabled(model.activity != nil)
            if model.missingAlias {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        missingAliasLabel
                        Spacer(minLength: 8)
                        aliases
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        missingAliasLabel
                        aliases
                    }
                }
            }
            if !model.missingAlias || model.copyCheckFailed { feedback }
        }
    }
}

private extension RemoteProjectsView {
    @ViewBuilder var aliases: some View {
        if !model.aliases.isEmpty {
            Menu(L10n.text("project.alias")) {
                ForEach(model.aliases, id: \.self) { alias in
                    Button {
                        model.pick(alias)
                        model.editingTarget = true
                    } label: { Text(verbatim: alias) }
                }
            }.fixedSize().accessibilityIdentifier("project.alias")
                .disabled(model.activity != nil)
        }
    }

    var destination: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.isError { feedback }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text(L10n.text("ui.ssh.host")).gridColumnAlignment(.trailing)
                    TextField(L10n.text("ui.ssh.host"), text: Binding(
                        get: { model.draft.fields.host },
                        set: { host in
                            if host != model.draft.fields.host { model.draft.alias = nil }
                            model.draft.fields.host = host
                        }
                    ), prompt: Text(L10n.text("ui.connect.hostPrompt")))
                    .accessibilityLabel(L10n.text("ui.ssh.host"))
                    .accessibilityIdentifier("project.host")
                    aliases
                }
                GridRow {
                    Text(L10n.text("project.folder"))
                    TextField(L10n.text("project.folder"), text: $model.draft.directory,
                              prompt: Text(verbatim: "/srv/app"))
                        .gridCellColumns(2)
                        .accessibilityLabel(L10n.text("project.folder"))
                        .accessibilityIdentifier("project.folder")
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .autocorrectionDisabled()
            DisclosureGroup(isExpanded: $advanced) {
                Grid(alignment: .leading, horizontalSpacing: 12) {
                    GridRow {
                        Text(L10n.text("ui.connect.user"))
                        HStack {
                            TextField(L10n.text("ui.connect.user"), text: $model.draft.fields.user,
                                      prompt: Text(L10n.text("ui.connect.userFromConfig")))
                                .accessibilityLabel(L10n.text("ui.connect.user"))
                                .accessibilityIdentifier("project.user")
                            Text(L10n.text("ui.ssh.port")).fixedSize()
                            TextField(L10n.text("ui.ssh.port"), text: $model.draft.fields.port)
                                .frame(width: 72)
                                .accessibilityLabel(L10n.text("ui.ssh.port"))
                                .accessibilityIdentifier("project.port")
                        }
                    }
                }
                .textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
                .padding(.top, 6)
            } label: {
                Text(L10n.text("ui.connect.advanced"))
            }
            if let message = model.draft.validationMessage,
               !model.draft.fields.host.isEmpty || !model.draft.directory.isEmpty {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.text("project.manual")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.activity == .saving)
    }

    private var missingAliasLabel: some View {
        Label {
            Text(L10n.text("project.aliasUnavailable"))
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("project.message")
    }

    func orphan(_ project: RemoteProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("project.detached")).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: project.target.displayName).fontWeight(.medium).textSelection(.enabled)
            Text(verbatim: project.directory).font(.callout.monospaced()).textSelection(.enabled)
        }
    }

    @ViewBuilder var feedback: some View {
        if let message = model.message {
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: model.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(model.isError ? Color.orange : Color.green)
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("project.message")
        }
    }

    var association: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                removeAssociationButton
                Spacer(minLength: 8)
                if model.canEdit && !model.isError { feedback }
                editAssociationButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                if model.canEdit && !model.isError { feedback }
                HStack {
                    removeAssociationButton
                    Spacer(minLength: 8)
                    editAssociationButtons
                }
            }
        }
        .buttonStyle(.borderless).disabled(model.activity != nil)
    }

    @ViewBuilder
    private var removeAssociationButton: some View {
        if model.saved != nil && !model.hasChanges {
            Button(L10n.text("project.removeAction"), role: .destructive) { confirm(.remove) }
                .fixedSize()
                .accessibilityIdentifier("project.remove")
        }
    }

    @ViewBuilder
    private var editAssociationButtons: some View {
        if model.hasChanges || (model.canEdit && model.saved != nil) {
            Button(L10n.text("common.cancel")) { model.cancelEditing() }.fixedSize()
        }
        if model.canEdit {
            Button(L10n.text("project.save")) { model.save() }
                .buttonStyle(.borderless).fontWeight(.semibold)
                .fixedSize()
                .accessibilityIdentifier("project.save")
                .disabled(model.missingAlias || model.draft.validationMessage != nil || !model.hasChanges)
        }
    }

    var actions: some View {
        HStack {
            Spacer()
            Button(L10n.text("project.sshAction")) { confirm(.ssh) }
                .accessibilityIdentifier("project.ssh")
            Button(L10n.text("project.sftpAction")) { confirm(.sftp) }
                .accessibilityIdentifier("project.sftp")
        }
        .cortaSecondaryGlassButton().controlSize(.large)
        .disabled(model.activity != nil || model.missingAlias || model.draft.validationMessage != nil)
    }

    var check: some View {
        Button(L10n.text("project.check")) { model.review() }
            .accessibilityIdentifier("project.check")
            .help(L10n.text("project.reviewNote"))
            .disabled(model.activity != nil || model.missingAlias || model.draft.validationMessage != nil)
    }

    var review: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("project.copies"), systemImage: "doc.on.doc").font(.headline)
                Spacer()
                check.buttonStyle(.borderless)
            }
            if let copies = model.copies {
                if copies.isEmpty {
                    Text(L10n.text("project.noCopies")).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Button { model.showingCopies = true } label: {
                        Label(L10n.text("panel.details") + " (\(copies.count))", systemImage: "chevron.right")
                    }.buttonStyle(.link)
                }
            } else if model.activity != .reviewing && !model.copyCheckFailed {
                Text(L10n.text("project.unchecked") + " · " + L10n.text("project.localCheck"))
                    .foregroundStyle(.secondary).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
