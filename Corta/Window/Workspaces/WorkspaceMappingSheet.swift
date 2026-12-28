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
    @State private var editRoots = false
    @State private var suggestedFolder: String?

    var body: some View {
        ScrollViewReader { scroll in
            content(scroll)
                .task(id: review.source) {
                    suggestedFolder = nil
                    let value = await review.suggestedFolder()
                    if !Task.isCancelled { suggestedFolder = value }
                }
        }
    }

    private func content(_ scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: CortaDesign.Spacing.row) {
                    header
                    if let mapping = review.mapping {
                        Button { editRoots.toggle() } label: {
                            rootSummary(mapping)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(editRoots ? L10n.text("menu.edit") : L10n.text("workspace.fullPath"))
                    }
                    // Keep the field identity stable when the first edit invalidates the preview.
                    if review.mapping == nil || editRoots {
                        roots
                        if let suggestedFolder {
                            Button {
                                review.target = suggestedFolder
                            } label: {
                                Label(suggestedFolder, systemImage: "folder.badge.questionmark")
                            }
                            .disabled(review.busy)
                        }
                        if WorkspacePaneStart.validPath(review.target) {
                            WorkspacePathControl(path: review.target) { review.target = $0 }
                                .frame(height: 24).disabled(review.busy)
                        }
                        if !review.relocating { saveOption }
                    }
                    if let mapping = review.mapping { preview(mapping) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(CortaDesign.Spacing.compactSheet)
                .disabled(review.busy || review.stale)
            }
            Divider()
            footer(scroll)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: review.mapping != nil) { editRoots = false }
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
            if review.mapping == nil {
                let key = review.relocating ? "workspace.relocateNote" : "workspace.reuseNote"
                Text(verbatim: L10n.text(key)).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func preview(_ mapping: WorkspaceMapping) -> some View {
        let matched = mapping.rows.filter { $0.assessment == .verified && $0.choice == .mapped }
        let visible = mapping.rows.filter { $0.assessment != .verified || $0.choice != .mapped }
        if review.saveCopy, !review.relocating, !editRoots {
            Text(verbatim: L10n.text("workspace.copyLayout") + " · " + review.name)
                .fixedSize(horizontal: false, vertical: true)
            if let issue = review.nameError {
                Text(verbatim: issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        Divider()
        if visible.contains(where: { $0.choice == .pending }) {
            Text(L10n.text("workspace.deferredNote"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(visible) { row in
            line(row, in: mapping)
            Divider()
        }
        if !matched.isEmpty {
            DisclosureGroup(L10n.format("workspace.matched", matched.count)) {
                ForEach(matched) { row in line(row, in: mapping) }
            }
        }
    }

    private func rootSummary(_ mapping: WorkspaceMapping) -> some View {
        let paths = WorkspacePaths.subtitles([mapping.sourceRoot, mapping.targetRoot])
        return HStack {
            Image(systemName: editRoots ? "chevron.down" : "chevron.right").font(.caption)
            Text(verbatim: paths[mapping.sourceRoot] ?? mapping.sourceRoot)
            Image(systemName: "arrow.right")
            Text(verbatim: paths[mapping.targetRoot] ?? mapping.targetRoot)
        }
        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        .help(mapping.sourceRoot + " → " + mapping.targetRoot)
    }

    private func line(_ row: WorkspaceMapping.Row, in mapping: WorkspaceMapping) -> some View {
        WorkspaceMappingLine(row: row, root: mapping.sourceRoot, target: mapping.targetRoot,
                             choose: { review.choose($0, for: row.id) },
                             replace: { pick(.replacement(row.id)) })
            .id(row.id)
    }

    private var roots: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text(verbatim: L10n.text("workspace.sourceFolder"))
                HStack(spacing: CortaDesign.Spacing.tight) {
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
        .cortaSecondaryGlassButton()
        .help(L10n.text("workspace.chooseFolder"))
        .accessibilityLabel(L10n.text(label) + " · " + L10n.text("workspace.chooseFolder"))
    }

    private var saveOption: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(L10n.text("workspace.copyLayout"), isOn: $review.saveCopy)
                .accessibilityIdentifier("workspace.copyLayout")
            if !review.saveCopy {
                Text(L10n.text("workspace.ordinaryNote")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TextField(L10n.text("workspace.name"), text: $review.name)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    .accessibilityIdentifier("workspace.copyName")
                if let error = review.nameError, !review.name.isEmpty {
                    Text(verbatim: error).foregroundStyle(.red).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: CortaDesign.Spacing.row) {
                footerStatus(scroll)
                Spacer(minLength: 4)
                footerButtons
            }
            VStack(alignment: .leading, spacing: 10) {
                footerStatus(scroll)
                HStack(spacing: CortaDesign.Spacing.row) {
                    Spacer(minLength: 0)
                    footerButtons
                }
            }
        }
        .padding(.horizontal, CortaDesign.Spacing.compactSheet).padding(.vertical, 14)
    }

    @ViewBuilder
    private func footerStatus(_ scroll: ScrollViewProxy) -> some View {
        if review.busy {
            ProgressView().controlSize(.small)
        } else if let issue = review.problem {
            Text(verbatim: issue)
                .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
        } else if let rows = review.mapping?.rows {
            let unresolved = rows.filter { !$0.isReady }
            if let first = unresolved.first {
                HStack(spacing: CortaDesign.Spacing.row) {
                    Button {
                        scroll.scrollTo(first.id, anchor: .center)
                    } label: {
                        Label(L10n.format("workspace.mappingLeft", unresolved.count), systemImage: "arrow.down.to.line")
                    }
                    .buttonStyle(.link).font(.callout).fixedSize()
                    .help(L10n.text("workspace.jump"))
                    .accessibilityIdentifier("workspace.nextMapping")
                    Button(L10n.text("workspace.deferRemaining")) { review.deferRemaining() }
                        .cortaSecondaryGlassButton().fixedSize()
                        .accessibilityIdentifier("workspace.deferRemaining")
                }
            } else {
                Text(verbatim: summary)
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        Button(L10n.text("common.cancel"), action: close)
            .cortaSecondaryGlassButton().fixedSize()
            .keyboardShortcut(.cancelAction).disabled(review.submitting)
        Button(primary, action: accept)
            .cortaPrimaryGlassButton().fixedSize()
            .keyboardShortcut(.defaultAction)
            .disabled(review.mapping == nil ? !review.canCheck : !review.canSubmit)
            .accessibilityIdentifier("workspace.applyMapping")
    }
}

private struct WorkspaceMappingLine: View {
    typealias Mapping = WorkspaceMapping
    let row: Mapping.Row
    let root: String
    let target: String
    let choose: (Mapping.Choice) -> Void
    let replace: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: CortaDesign.Spacing.row) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: L10n.format("workspace.affectedPanes", row.count))
                        .font(.callout).foregroundStyle(.secondary)
                    if row.choice == .pending {
                        Text(L10n.text("workspace.pendingDirectory")).font(.callout)
                    } else if row.assessment == .targetUnavailable && !row.isReady {
                        Text(L10n.text("workspace.mapMissing")).font(.callout)
                    }
                    folder(row.path, symbol: "folder")
                    if let resolved = row.original?.path, resolved != row.path {
                        folder(resolved, symbol: "arrow.turn.down.right")
                    }
                    if let destination, row.choice != .pending {
                        folder(destination, symbol: row.isReady ? "arrow.right.circle.fill" : "questionmark.circle")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            } label: {
                VStack(alignment: .leading, spacing: CortaDesign.Spacing.tight) {
                    HStack(spacing: 6) {
                        if !row.isReady {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(verbatim: WorkspacePathLabel.short(row.path, under: root))
                            .font(.headline).lineLimit(1).truncationMode(.middle).help(row.path)
                    }
                    if !row.isReady, let reason {
                        Text(verbatim: reason).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if row.choice != .pending, let destination {
                        Text(verbatim: "→ " + WorkspacePathLabel.short(destination, under: target))
                            .font(.callout).foregroundStyle(.secondary).help(destination)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            menu
        }
        .padding(.vertical, 2)
    }

    private var destination: String? {
        row.confirmed?.path ?? row.destination?.path ?? row.suggested
    }

    private func folder(_ path: String, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: CortaDesign.Spacing.item) {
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
        case .targetUnavailable: L10n.text("workspace.shortMissing")
        }
    }

    private var decision: String {
        switch row.choice {
        case .mapped: L10n.text("workspace.acceptMapping")
        case .original: L10n.text("workspace.keepOriginal")
        case .replacement: L10n.text("workspace.chosenFolder")
        case .pending: L10n.text("workspace.later")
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
            Text(verbatim: decision)
        }
        .fixedSize()
        .accessibilityLabel(row.path + " · " + decision)
    }
}
