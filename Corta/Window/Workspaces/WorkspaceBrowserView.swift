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

struct WorkspaceBrowserView: View {
    let selection: WorkspaceSelection
    let managing: Bool
    let fieldReady: (NSSearchField) -> Void
    let act: (WorkspaceBrowser.Intent) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let item = selection.detail {
                WorkspaceDetails(item: item, readOnly: selection.readOnly, act: act)
            } else {
                WorkspaceSearchField(selection: selection, fieldReady: fieldReady)
                    .frame(height: 30)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                Divider()
                if selection.readOnly {
                    Label(L10n.text("workspace.readOnly"), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.top, 10)
                }
                if selection.rows.isEmpty { empty } else { results }
                Divider()
                footer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            let isNew = selection.all.isEmpty
            Image(systemName: isNew ? "square.grid.2x2" : "magnifyingglass")
                .font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: L10n.text(isNew ? "workspace.empty" : "search.noResults"))
                .font(.title3.weight(.semibold))
            if isNew {
                Text(verbatim: L10n.text("workspace.explanation"))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 345).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    group(selection.rows.filter { $0.action.isLive }, heading: "workspace.openGroup")
                    group(selection.rows.filter { !$0.action.isLive }, heading: "workspace.closedGroup")
                }
                .padding(.horizontal, 9).padding(.bottom, 10)
            }
            .onChange(of: selection.selected, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder
    private func group(_ rows: [WorkspaceItem], heading: String) -> some View {
        if !rows.isEmpty {
            Text(verbatim: L10n.text(heading))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 10).padding(.top, 10).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                WorkspaceBrowserRow(
                    item: row, selected: row.id == selection.selected, managing: managing,
                    unavailable: selection.unavailable.contains(row.id), readOnly: selection.readOnly, act: act)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !managing {
                Button {
                    act(.manage)
                } label: {
                    Label(L10n.text("workspace.manageAction"), systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly).font(.title3)
                }
                .buttonStyle(.plain).help(L10n.text("workspace.manageAction"))
                .accessibilityIdentifier("workspace.manage")
            }
            Spacer(minLength: 0)
            if let footer = selection.footer {
                Button { act(.review) } label: {
                    Label(footer, systemImage: "macwindow")
                        .lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.glass)
                .disabled(selection.readOnly)
                .help(footer).accessibilityIdentifier("workspace.review")
            } else {
                Button(L10n.text("common.close")) { act(.dismiss) }.buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct WorkspaceSearchField: NSViewRepresentable {
    let selection: WorkspaceSelection
    let fieldReady: (NSSearchField) -> Void

    /// SwiftUI can construct the replacement field a turn before it
    /// joins the panel when navigating back from layout details.
    private final class SearchField: NSSearchField {
        var didAttach: ((NSSearchField) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { didAttach?(self) }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let selection: WorkspaceSelection
        init(_ selection: WorkspaceSelection) { self.selection = selection }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            selection.search(field.stringValue)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection) }

    func makeNSView(context: Context) -> WorkspaceFieldContainer {
        let field = SearchField()
        field.delegate = context.coordinator
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = L10n.text("workspace.search")
        field.setAccessibilityLabel(L10n.text("workspace.search"))
        field.setAccessibilityIdentifier("workspace.search")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.sendsSearchStringImmediately = true
        field.recentsAutosaveName = nil
        field.maximumRecents = 0
        field.stringValue = selection.query
        field.didAttach = fieldReady
        return WorkspaceFieldContainer(field)
    }

    func updateNSView(_ container: WorkspaceFieldContainer, context: Context) {
        let field = container.field
        if field.currentEditor() == nil, field.stringValue != selection.query { field.stringValue = selection.query }
    }
}

extension WorkspaceItem {
    var countLabel: String {
        if let liveTabs { return L10n.format("workspace.liveCount", record.tabs.count, liveTabs) }
        return L10n.format("workspace.counts", record.tabs.count, record.panes.count)
    }

    func label(unavailable: Bool) -> String {
        var parts = [record.name, subtitle, action.title, countLabel]
        if unavailable && action == .open { parts.append(L10n.text("workspace.checkFolder")) }
        return parts.joined(separator: ", ")
    }
}

private struct WorkspaceBrowserRow: View {
    let item: WorkspaceItem
    let selected: Bool
    let managing: Bool
    let unavailable: Bool
    let readOnly: Bool
    let act: (WorkspaceBrowser.Intent) -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        HStack(spacing: 8) {
            Button { act(.select(item)) } label: {
                HStack(spacing: 10) {
                    // The checkmark describes the current window. Its
                    // implicit selected trait would compete with the row
                    // the keyboard actually highlights.
                    Image(systemName: symbol)
                        .accessibilityHidden(true)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.record.name)
                            .font(.body.weight(.medium)).truncationMode(.tail)
                        HStack(spacing: 6) {
                            if unavailable && item.action == .open {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange).help(L10n.text("workspace.checkFolder"))
                            }
                            Text(verbatim: item.subtitle).truncationMode(.middle)
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        if managing, item.subtitle != item.countLabel {
                            Text(verbatim: item.countLabel).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if managing {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: item.action.title)
                            .font(.callout).foregroundStyle(.secondary).layoutPriority(1)
                    }
                }
                .lineLimit(1).padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.label(unavailable: unavailable))
            .accessibilityHint(managing ? L10n.text("workspace.inspect") : item.action.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("workspace.row.\(item.id.uuidString)")
            .contextMenu { actions }
            Menu { actions } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L10n.format("workspace.more", item.record.name))
            .help(L10n.format("workspace.more", item.record.name))
        }
        .padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Color.accentColor.opacity(0.15) : Color.clear)
                .overlay {
                    if differentiate && selected {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 1.5)
                    }
                }
        }
    }

    private var symbol: String {
        switch item.action {
        case .current: "checkmark.circle"
        case .closing: "exclamationmark.circle"
        case .opening: "clock"
        case .focus: "macwindow"
        case .open: "square.grid.2x2"
        }
    }

    @ViewBuilder private var actions: some View {
        Button(L10n.text("workspace.inspect")) { act(.inspect(item)) }
        WorkspaceEditActions(item: item, readOnly: readOnly, act: act)
    }
}

struct WorkspaceEditActions: View {
    let item: WorkspaceItem
    let readOnly: Bool
    let act: (WorkspaceBrowser.Intent) -> Void

    var body: some View {
        Button(L10n.text("workspace.renameAction")) { act(.rename(item)) }.disabled(readOnly)
        WorkspaceMappingActions(item: item, readOnly: readOnly, act: act)
        Divider()
        Button(L10n.text("project.command")) { act(.project(item)) }
        Divider()
        Button(L10n.text("workspace.removeAction"), role: .destructive) { act(.remove(item)) }.disabled(readOnly)
    }
}
