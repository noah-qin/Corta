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

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            if model.activity == .loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.snapshot == nil {
                empty(L10n.text("project.unavailable"), icon: "exclamationmark.triangle")
            } else if model.selection == nil {
                empty(L10n.text(model.layouts.isWritable ? "project.empty" : "workspace.readOnly"),
                      icon: "square.grid.2x2")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let record = model.selected {
                            local(record)
                            if model.canEdit { destination } else { Text(L10n.text("workspace.readOnly")) }
                        } else if let saved = model.saved {
                            orphan(saved)
                        }
                        association
                        if let message = model.message {
                            Label(message, systemImage: model.isError ? "exclamationmark.triangle" : "checkmark.circle")
                                .foregroundStyle(model.isError ? Color.primary : Color.secondary)
                                .accessibilityIdentifier("project.message")
                        }
                        if model.canEdit {
                            Divider()
                            review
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
        .accessibilityIdentifier("project.panel")
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let selection = model.selection {
                Picker(L10n.text("workspace.name"), selection: Binding(
                    get: { model.selection ?? selection }, set: { model.select($0) }
                )) {
                    ForEach(model.choices) { choice in Text(verbatim: choice.title).tag(choice.id) }
                }
                .lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("project.workspace")
                .disabled(model.activity == .saving || model.activity == .loading)
            } else {
                Text(L10n.text("workspace.savedLayouts")).font(.headline)
            }
            Spacer(minLength: 0)
            if model.activity != nil && model.activity != .loading { ProgressView().controlSize(.small) }
            Button { model.load() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel(L10n.text("project.reload")).help(L10n.text("project.reload"))
            .accessibilityIdentifier("project.reload")
            .disabled(model.activity != nil)
        }
    }

    private func empty(_ title: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(verbatim: title).multilineTextAlignment(.center).frame(maxWidth: 325)
        }
        .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var destination: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.text("project.remote"), systemImage: "network").font(.headline)
                Spacer()
                if !model.aliases.isEmpty {
                    Menu(L10n.text("project.alias")) {
                        ForEach(model.aliases, id: \.self) { alias in
                            Button { model.pick(alias) } label: { Text(verbatim: alias) }
                        }
                    }.fixedSize().accessibilityIdentifier("project.alias")
                }
            }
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
                }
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
                GridRow {
                    Text(L10n.text("project.folder"))
                    TextField(L10n.text("project.folder"), text: $model.draft.directory,
                              prompt: Text(verbatim: "/srv/app"))
                        .accessibilityLabel(L10n.text("project.folder"))
                        .accessibilityIdentifier("project.folder")
                }
            }
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            Text(L10n.text("project.manual")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.activity == .saving)
    }

    private func orphan(_ project: RemoteProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("project.detached"))
            Text(verbatim: project.target.displayName).fontWeight(.medium).textSelection(.enabled)
            Text(verbatim: project.directory).font(.callout.monospaced()).textSelection(.enabled)
        }
    }

    private var association: some View {
        HStack {
            if model.saved != nil {
                Button(L10n.text("project.removeAction"), role: .destructive) { confirm(.remove) }
                    .accessibilityIdentifier("project.remove")
            }
            Spacer()
            if model.canEdit {
                Button(L10n.text("project.save")) { model.save() }
                    .accessibilityIdentifier("project.save")
            }
        }.disabled(model.activity != nil)
    }

    private var actions: some View {
        HStack {
            Spacer()
            Button(L10n.text("project.sshAction")) { confirm(.ssh) }
                .accessibilityIdentifier("project.ssh")
            Button(L10n.text("project.sftpAction")) { confirm(.sftp) }
                .accessibilityIdentifier("project.sftp")
        }
        .disabled(model.activity != nil)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.text("project.copies"), systemImage: "doc.on.doc").font(.headline)
                Spacer()
                Button(L10n.text("project.check")) { model.review() }
                    .accessibilityIdentifier("project.check")
                    .disabled(model.activity != nil)
            }
            Text(L10n.text("project.reviewNote")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let copies = model.copies {
                if copies.isEmpty { Text(L10n.text("project.noCopies")) }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(copies) { copy in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: SFTPBrowserModel.peerText(copy.path, limit: 4_096))
                                .font(.callout.monospaced()).textSelection(.enabled)
                            Label(copy.status, systemImage: copy.needsReview ? "exclamationmark.circle" : "checkmark")
                                .fontWeight(.medium)
                            if !copy.detail.isEmpty { Text(verbatim: copy.detail).foregroundStyle(.secondary) }
                        }
                        .accessibilityElement(children: .combine)
                        Divider()
                    }
                }
                .accessibilityIdentifier("project.copies")
            }
        }
    }
}
