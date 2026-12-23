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

struct WorkspaceReviewSheet: View {
    @Bindable var review: WorkspaceReview
    let fieldReady: (NSTextField) -> Void
    let choose: (Int, WorkspacePaneStart.Kind) -> Void
    let focusStart: (UUID) -> Void
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 0) {
                WorkspaceReviewHeader(review: review, scroll: scroll, fieldReady: fieldReady,
                                      focusStart: focusStart, save: save)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 17)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if review.mode == .saveAs, let original = review.original {
                            Text(L10n.format("workspace.saveAsNote", original.name))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if review.mode == .update {
                            updateSummary(scroll)
                        } else {
                            diagrams
                            ForEach(review.rows.indices, id: \.self) { index in
                                let row = review.rows[index]
                                if row.place.ordinal == 0 && review.capture.tabs[row.place.index].imported {
                                    Label(L10n.text("workspace.importedTab") + " · " + row.place.title,
                                          systemImage: "rectangle.badge.plus").font(.callout)
                                }
                                start(index, in: scroll)
                            }
                        }
                        Text(L10n.text("workspace.privacy"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                }
                .disabled(review.isChecking || review.isSaving || review.obsolete)
                Divider()
                WorkspaceReviewFooter(review: review, cancel: cancel, save: save)
            }
        }
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .buttonBorderShape(.capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.review")
    }

    private var diagrams: some View {
        WorkspaceDiagrams(review: review)
            .padding(10)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder
    private func updateSummary(_ scroll: ScrollViewProxy) -> some View {
        let other = review.rows.indices.filter { !review.rows[$0].showInSummary }
        ForEach(review.rows.indices.filter { review.rows[$0].showInSummary }, id: \.self) {
            start($0, in: scroll)
        }
        removed
        DisclosureGroup(isExpanded: $review.showingLayout) {
            diagrams
            ForEach(review.capture.tabs.indices, id: \.self) { index in
                let tab = review.capture.tabs[index]
                if tab.imported || review.original?.tabs.contains(where: { $0.id == tab.id }) != true {
                    let kind = L10n.text(tab.imported ? "workspace.importedTab" : "workspace.addedTab")
                    let title = tab.customTitle ?? L10n.format("workspace.tab", index + 1)
                    Label(kind + " · " + title, systemImage: "rectangle.badge.plus")
                        .font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ForEach(other, id: \.self) { start($0, in: scroll) }
        } label: {
            Text(L10n.text("workspace.layoutDetails"))
                .fontWeight(.medium)
            if !other.isEmpty {
                Text(L10n.format("workspace.keptStarts", other.count))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .accessibilityIdentifier("workspace.layoutDetails")
    }

    private func start(_ index: Int, in scroll: ScrollViewProxy) -> some View {
        let id = review.rows[index].id
        return VStack(alignment: .leading, spacing: 0) {
            if !review.rows[index].needsConfirmation { Divider() }
            WorkspaceStartRow(
                row: $review.rows[index], reveal: { scroll.scrollTo(id) },
                chooseFolder: { kind in choose(index, kind) })
        }
        .id(id)
    }

    @ViewBuilder
    private var removed: some View {
        if !review.removed.isEmpty || !review.removedTabs.isEmpty {
            Divider()
            Label(L10n.text("workspace.removed"), systemImage: "minus.circle")
                .fontWeight(.semibold)
            Text(L10n.format("workspace.removedCounts", review.removedTabs.count, review.removed.count))
                .font(.callout.weight(.medium))
            ForEach(review.removedTabs) { tab in
                let index = review.original?.tabs.firstIndex { $0.id == tab.id } ?? 0
                Text(verbatim: tab.displayName(index: index) + " · " + L10n.format("workspace.tab", index + 1))
            }
            ForEach(review.removed) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: entry.place.label)
                    Text(verbatim: WorkspaceCapture.Proposal(entry.pane.start).description)
                        .textSelection(.enabled)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Text(L10n.text("workspace.removedNote")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct WorkspaceReviewHeader: View {
    @Bindable var review: WorkspaceReview
    let scroll: ScrollViewProxy
    let fieldReady: (NSTextField) -> Void
    let focusStart: (UUID) -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.3.group")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: review.heading)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .help(review.heading)
                    Text(verbatim: counts)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("workspace.counts")
                }
                Spacer(minLength: 0)
                if !review.isChecking, review.remaining > 0 {
                    Button {
                        if let row = review.rows.first(where: \.needsConfirmation) {
                            scroll.scrollTo(row.id, anchor: .center)
                            focusStart(row.id)
                        }
                    } label: {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(L10n.format("workspace.remaining", review.remaining))
                                .font(.caption).foregroundStyle(.secondary)
                            Label(L10n.text("workspace.jump"), systemImage: "arrow.down.to.line")
                                .font(.callout.weight(.medium))
                        }
                        .fixedSize()
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("workspace.nextChoice")
                }
            }
            if review.mode != .update {
                HStack(spacing: 12) {
                    Text(L10n.text("workspace.name")).font(.body.weight(.medium))
                    WorkspaceNameField(text: $review.name, fieldReady: fieldReady, save: save)
                        .frame(height: 28)
                        .disabled(review.isSaving || review.obsolete)
                }
                if let problem = review.nameProblem {
                    Text(verbatim: problem).font(.caption).foregroundStyle(.red)
                        .accessibilityIdentifier("workspace.nameProblem")
                }
            }
        }
    }

    private var counts: String {
        let next = L10n.format("workspace.counts", review.capture.tabs.count, review.rows.count)
        guard review.mode == .update, let saved = review.original else { return next }
        let old = L10n.format("workspace.counts", saved.tabs.count, saved.panes.count)
        let result = L10n.text("workspace.before") + "  " + old + "   →   " + L10n.text("workspace.after") + "  " + next
        if review.remaining != 1 { return result }
        return L10n.format("workspace.remaining", review.remaining) + "  ·  " + result
    }
}

private struct WorkspaceReviewFooter: View {
    let review: WorkspaceReview
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = review.errorMessage {
                Text(verbatim: error).foregroundStyle(.red)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("workspace.saveError")
            }
            HStack(spacing: 12) {
                if review.isSaving || review.isChecking {
                    ProgressView().controlSize(.small)
                } else if review.rows.contains(where: { $0.unavailable != nil }) && !review.obsolete {
                    Button(L10n.text("workspace.checkAgain")) {
                        review.errorMessage = nil
                        review.scheduleDirectoryCheck()
                    }
                    .buttonStyle(.link)
                } else if review.canSave {
                    Label(L10n.text("workspace.confirmed"), systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button(L10n.text("common.cancel"), action: cancel)
                            .buttonStyle(.glass)
                            .keyboardShortcut(.cancelAction)
                            .disabled(review.isSaving)
                        Button(L10n.text(review.mode == .update ? "workspace.update" : "ui.common.save"), action: save)
                            .buttonStyle(.glassProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!review.canSave)
                            .accessibilityIdentifier("workspace.save")
                    }
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }
}
