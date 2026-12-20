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

struct WorkspaceMappingSheet: View {
    @Bindable var review: WorkspaceMappingReview
    let pick: (WorkspaceMappingPanel.Picker) -> Void
    let close: () -> Void
    let accept: () -> Void

    var body: some View {
        ScrollViewReader { scroll in
            content(scroll)
        }
    }

    private func content(_ scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    roots
                    if !review.relocating { saveOption }
                    if let mapping = review.mapping {
                        Divider()
                        ForEach(mapping.rows) { row in
                            WorkspaceMappingLine(row: row, choose: { review.choose($0, for: row.id) },
                                                 replace: { pick(.replacement(row.id)) })
                                .id(row.id)
                            Divider()
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .disabled(review.busy || review.stale)
            }
            Divider()
            footer(scroll)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "square.grid.2x2")
                    .foregroundStyle(.secondary)
                Text(verbatim: review.saved.name).font(.headline)
                    .lineLimit(1).truncationMode(.middle).help(review.saved.name)
                Spacer()
                Text(verbatim: L10n.format("workspace.counts", review.saved.tabs.count, review.saved.panes.count))
                    .foregroundStyle(.secondary)
            }
            let key = review.relocating ? "workspace.relocateNote" : "workspace.reuseNote"
            Text(verbatim: L10n.text(key)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
        }
    }

    private var roots: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text(verbatim: L10n.text("workspace.sourceFolder"))
                HStack(spacing: 4) {
                    pathField("workspace.sourceFolder", text: $review.source)
                    Menu {
                        ForEach(review.saved.startPaths, id: \.self) { path in
                            Button { review.source = path } label: { Text(verbatim: path) }
                        }
                    } label: { Image(systemName: "clock") }
                    .fixedSize().help(L10n.text("workspace.savedFolders"))
                    .accessibilityLabel(L10n.text("workspace.savedFolders"))
                }
                browse(.source, label: "workspace.sourceFolder")
            }
            GridRow {
                Text(verbatim: L10n.text("workspace.targetFolder"))
                pathField("workspace.targetFolder", text: $review.target)
                browse(.target, label: "workspace.targetFolder")
            }
        }
    }

    private func pathField(_ key: String, text: Binding<String>) -> some View {
        TextField(L10n.text("workspace.absolutePath"), text: text)
            .textFieldStyle(.roundedBorder).controlSize(.large)
            .accessibilityLabel(L10n.text(key)).accessibilityIdentifier(key)
    }

    private func browse(_ picker: WorkspaceMappingPanel.Picker, label: String) -> some View {
        Button { pick(picker) } label: {
            Image(systemName: "folder")
        }
        .help(L10n.text("workspace.chooseFolder"))
        .accessibilityLabel(L10n.text(label) + " · " + L10n.text("workspace.chooseFolder"))
    }

    private var saveOption: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L10n.text("workspace.copyLayout"), isOn: $review.saveCopy)
                .accessibilityIdentifier("workspace.copyLayout")
            if review.saveCopy {
                TextField(L10n.text("workspace.name"), text: $review.name)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    .accessibilityIdentifier("workspace.copyName")
                if let error = review.nameError, !review.name.isEmpty {
                    Text(verbatim: error).foregroundStyle(.red).font(.callout)
                }
            }
        }
    }

    private var primary: String {
        if review.mapping == nil { return L10n.text("workspace.previewFolders") }
        if review.relocating { return L10n.text("workspace.updateFolders") }
        return L10n.text(review.saveCopy ? "workspace.copyLayout" : "workspace.openTemporary")
    }

    private var summary: String {
        if review.temporary { return L10n.text("workspace.ordinaryNote") }
        return L10n.text(review.relocating ? "workspace.sourceUnchanged" : "workspace.copyClosed")
    }

    private func footer(_ scroll: ScrollViewProxy) -> some View {
        HStack(spacing: 12) {
            if review.busy {
                ProgressView().controlSize(.small)
            } else if let issue = review.problem {
                Text(verbatim: issue)
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if let rows = review.mapping?.rows {
                let unresolved = rows.filter { !$0.isReady }
                if let first = unresolved.first {
                    Button {
                        scroll.scrollTo(first.id, anchor: .center)
                    } label: {
                        Label(L10n.format("workspace.mappingLeft", unresolved.count), systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(.link).font(.callout)
                    .help(L10n.text("workspace.jump"))
                    .accessibilityIdentifier("workspace.nextMapping")
                } else {
                    Text(verbatim: summary)
                        .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button(L10n.text("common.cancel"), action: close)
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction).disabled(review.submitting)
            Button(primary, action: accept)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(review.mapping == nil ? !review.canCheck : !review.canSubmit)
                .accessibilityIdentifier("workspace.applyMapping")
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
    }
}

private struct WorkspaceMappingLine: View {
    typealias Mapping = WorkspaceMapping
    let row: Mapping.Row
    let choose: (Mapping.Choice) -> Void
    let replace: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: (row.path as NSString).lastPathComponent)
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: L10n.format("workspace.affectedPanes", row.count))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                menu
                    .tint(row.isReady ? Color.secondary : Color.accentColor)
            }
            folder(row.path, symbol: "folder")
            if let resolved = row.original?.path, resolved != row.path, row.canKeepOriginal {
                folder(resolved, symbol: "arrow.turn.down.right")
            }
            if row.choice == .pending {
                Label(L10n.text("workspace.pendingDirectory"), systemImage: "pause.circle")
            } else if let path = row.confirmed?.path ?? row.destination?.path ?? row.suggested {
                folder(path, symbol: row.isReady ? "arrow.right.circle.fill" : "questionmark.circle")
            }
            if let reason {
                Label {
                    Text(verbatim: reason)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func folder(_ path: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
            Text(verbatim: path).font(.system(.callout, design: .monospaced))
                .foregroundStyle(symbol == "folder" ? Color.secondary : Color.primary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private var reason: String? {
        switch row.assessment {
        case .verified: nil
        case .outsideSource: L10n.text("workspace.mapOutside")
        case .sourceLink: L10n.text("workspace.mapSourceLink")
        case .targetLink: L10n.text("workspace.mapTargetLink")
        case .sourceUnverified: L10n.text("workspace.mapSourceUnknown")
        case .targetUnavailable: L10n.text("workspace.mapMissing")
        }
    }

    private var decision: String {
        switch row.choice {
        case .mapped: L10n.text("workspace.acceptMapping")
        case .original: L10n.text("workspace.keepOriginal")
        case .replacement: L10n.text("workspace.chosenFolder")
        case .pending: L10n.text("workspace.leavePending")
        case nil: L10n.text("workspace.chooseDestination")
        }
    }

    private var menu: some View {
        Menu {
            if row.destination != nil {
                Button(L10n.text("workspace.acceptMapping")) { choose(.mapped) }
            }
            if row.canKeepOriginal {
                Button(L10n.text("workspace.keepOriginal")) { choose(.original) }
            }
            Button(L10n.text("workspace.chooseOther"), action: replace)
            Button(L10n.text("workspace.leavePending")) { choose(.pending) }
        } label: {
            Label(decision, systemImage: row.isReady ? "checkmark.circle" : "exclamationmark.circle")
        }
        .fixedSize()
        .accessibilityLabel(row.path + " · " + decision)
    }
}
