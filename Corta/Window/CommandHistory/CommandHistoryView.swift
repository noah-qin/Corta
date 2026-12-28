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

import CortaTerminal
import SwiftUI

/// The SwiftUI half of the command history window;
/// `CommandHistoryModel` is the other half, and `CommandHistoryController`
/// only hosts this view in an `NSHostingController` and forwards `show(for:)`.
struct CommandHistoryView: View {
    @Bindable var model: CommandHistoryModel
    @State private var clearing: TerminalSession?

    /// The window's content size, fixed: the controller builds the window
    /// from it.
    static let size = CGSize(width: 700, height: 500)

    var body: some View {
        let rows = model.rows
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 14) {
                searchField
                filterRow
                results(rows)
                if let notice = model.lastNotice {
                    HStack {
                        Label(notice, systemImage: model.reviewing ? "info.circle" : "exclamationmark.triangle")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        if model.reviewing {
                            Button(L10n.text("common.close")) { model.onDismiss?() }
                        }
                    }
                }
                HStack {
                    if model.noPaneMessage == nil {
                        Text(L10n.format("commandHistory.count", rows.count))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.text("commandHistory.clear")) { clearing = model.pane?.session }
                        .cortaSecondaryGlassButton()
                        .controlSize(.large)
                        .disabled(model.noPaneMessage != nil || !model.hasRecords)
                        .alert(
                            L10n.text("commandHistory.confirmClear"),
                            isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                            presenting: clearing
                        ) { session in
                            Button(L10n.text("common.cancel"), role: .cancel) {}
                            Button(L10n.text("commandHistory.clear"), role: .destructive) {
                                if model.pane?.session === session { model.clearHistory() }
                            }
                        }
                }
            }
        }
        .task(id: model.projectLookupPaths) { await model.resolveProjectRoots() }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
    }

    /// A capsule of glass, as the connect sheet's host field.
    private var searchField: some View {
        HStack(spacing: 10) {
            CommandSearchField(text: $model.query, prompt: L10n.text("commandHistory.searchPlaceholder"), size: 15)
                .accessibilityLabel(L10n.text("commandHistory.searchLabel"))
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// Where it ran, how it ended, which machine: large capsules, each its
    /// own width.
    private var filterRow: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $model.directoryOnly) {
                Label(L10n.text("commandHistory.thisDirectory"), systemImage: "folder")
            }
            Toggle(isOn: $model.projectOnly) {
                Label(L10n.text("commandHistory.thisProject"), systemImage: "shippingbox")
            }
            Picker(selection: $model.exitFilter) {
                ForEach(CommandHistoryModel.ExitFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            } label: { Text(L10n.text("commandHistory.exitAny")) }
            .labelsHidden()
            // "Which machine did it run on", alongside the existing
            // where-did-it-run filters. The hosts on offer are the ones this
            // pane's records actually name (`CommandHistoryModel.knownHosts`).
            Picker(selection: $model.hostScope) {
                Text(L10n.text("commandHistory.hostAny"))
                    .tag(CommandHistoryModel.HostScope.any)
                Text(L10n.text("commandHistory.hostLocal"))
                    .tag(CommandHistoryModel.HostScope.local)
                ForEach(model.knownHosts, id: \.self) { host in
                    Text(RemoteContext.displayText(host)).tag(CommandHistoryModel.HostScope.host(host))
                }
            } label: { Text(L10n.text("commandHistory.hostAny")) }
            .labelsHidden()
            Spacer(minLength: 0)
        }
        .toggleStyle(.button)
        .cortaSecondaryGlassButton()
        .fixedSize(horizontal: true, vertical: false)
        .controlSize(.large)
    }

    /// Keep the scrollable results independent of the glass controls.
    private func results(_ rows: [CommandHistoryModel.Row]) -> some View {
        Group {
            if let message = model.noPaneMessage {
                CortaEmptyState(symbol: "terminal", title: message) {
                    Button(TerminalCommand.newWindow.title) {
                        model.onDismiss?()
                        (NSApp.delegate as? AppDelegate)?.newDocument(nil)
                    }
                    .cortaSecondaryGlassButton()
                }
            } else if rows.isEmpty && model.hasRecords {
                if model.hasMatchesOutsideScopeFilters {
                    CortaEmptyState(
                        symbol: "magnifyingglass",
                        title: L10n.text("search.noResults"),
                        message: L10n.text("commandHistory.filteredOut")
                    ) {
                        Button(L10n.text("commandHistory.clearScopeFilters")) { model.clearScopeFilters() }
                            .cortaSecondaryGlassButton()
                    }
                } else if model.unsearchableRecordCount > 0 {
                    CortaEmptyState(
                        symbol: "magnifyingglass",
                        title: L10n.text("search.noResults"),
                        message: L10n.format("commandHistory.unsearchableRecords", model.unsearchableRecordCount)
                    ) {
                        Button(L10n.text("commandHistory.resetFilters")) { model.resetFilters() }
                            .cortaSecondaryGlassButton()
                    }
                } else {
                    CortaEmptyState(symbol: "magnifyingglass", title: L10n.text("search.noResults")) {
                        Button(L10n.text("commandHistory.resetFilters")) { model.resetFilters() }
                            .cortaSecondaryGlassButton()
                    }
                }
            } else if rows.isEmpty {
                CortaEmptyState(symbol: "clock.arrow.circlepath", title: L10n.text("commandHistory.empty"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { row in
                            CommandHistoryRowView(row: row, model: model, source: model.sourceID)
                        }
                    }
                    .padding(6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: CortaDesign.Radius.card, style: .continuous))
        .cortaContentSurface()
    }
}

private struct CommandHistoryRowView: View {
    let row: CommandHistoryModel.Row
    let model: CommandHistoryModel
    let source: UUID
    @State private var isHovered = false

    private func actionLabel(_ label: some View) -> some View {
        label.padding(.horizontal, CortaDesign.Spacing.tight)
            .frame(minWidth: CortaDesign.Metrics.compactTarget, minHeight: CortaDesign.Metrics.compactTarget)
            .contentShape(.rect)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: row.statusSymbolName)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(row.timestamp)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            // The command itself, monospaced: what the row is *about*. A
            // record whose prompt line has scrolled away says so rather
            // than showing a blank — the timestamp and status still stand.
            Text(row.commandText ?? L10n.text("commandHistory.textGone"))
                .font(Font(CommandHistoryModel.commandFont()))
                .foregroundStyle(row.commandText == nil ? .tertiary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                // Run compares the command's width with this one: narrower
                // than the text, the tail was cut.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if source == model.sourceID { model.noteShownCommandWidth(width, id: row.id) }
                }
                .help(row.commandText ?? "")
            Text(row.directoryText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.directoryTooltip ?? "")
            Spacer(minLength: 8)
            HStack(spacing: CortaDesign.Spacing.item) {
                Button {
                    model.activate(source: source, finding: true) { model.find(id: row.id) }
                } label: {
                    actionLabel(Text(L10n.text("commandHistory.find")))
                }
                Button {
                    model.activate(source: source) { model.fill(id: row.id) }
                } label: {
                    actionLabel(Text(L10n.text("commandHistory.fill")))
                }
                .disabled(!row.canFillOrRun)
                Divider().frame(height: CortaDesign.Metrics.compactTarget)
                Button {
                    model.activate(source: source) { model.run(id: row.id, shown: row.commandText) }
                } label: {
                    actionLabel(Label(L10n.text("commandHistory.run"), systemImage: "play.fill"))
                }
                .disabled(!row.canFillOrRun)
            }
            .disabled(model.reviewing)
            .buttonStyle(.borderless)
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                    in: .rect(cornerRadius: CortaDesign.Radius.control, style: .continuous))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.accessibilityLabel)
    }
}
