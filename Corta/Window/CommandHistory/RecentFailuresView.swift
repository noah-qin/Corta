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

struct RecentFailuresView: View {
    let selection: FailureSelection
    let refresh: () -> Void
    let jump: (RecentFailures.Target) -> Void
    let inspect: (RecentFailures.Target) -> Void

    @State private var showingCoverage = false

    var body: some View {
        VStack(spacing: 0) {
            if let notice = selection.notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.primary)
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(.orange.opacity(0.12), in: .rect(cornerRadius: CortaDesign.Radius.control))
                    .padding(.horizontal, 16).padding(.bottom, 10)
                    .accessibilityIdentifier("failures.notice")
            }
            Text(verbatim: selection.summary.counts)
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, CortaDesign.Spacing.section).padding(.vertical, CortaDesign.Spacing.item)
            Divider()
            if selection.summary.rows.isEmpty {
                empty
            } else {
                results
            }
            Divider()
            HStack {
                Button(action: refresh) {
                    Label(L10n.text("failure.refresh"), systemImage: "arrow.clockwise")
                }
                .cortaSecondaryGlassButton()
                .keyboardShortcut("r").accessibilityIdentifier("failures.refresh")
                Button {
                    showingCoverage.toggle()
                } label: {
                    Image(systemName: "info.circle").cortaIconTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("panel.details"))
                .help(selection.summary.counts)
                .popover(isPresented: $showingCoverage) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: selection.summary.counts).fontWeight(.medium)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: selection.summary.coverage).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 300, alignment: .leading).padding(16)
                }
                Spacer()
                if selection.summary.rows.isEmpty && (!hasHistory || selection.summary.unavailable > 0) {
                    Button(L10n.text("settings.label.shellIntegration")) {
                        let settings = SettingsWindowController.shared
                        settings.navigation.open(.control(.shellIntegration))
                        settings.show(nil)
                    }
                    .cortaSecondaryGlassButton()
                } else if selection.current != nil {
                    Button {
                        if let target = selection.current?.id { inspect(target) }
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: L10n.text("diagnostics.inspect")).fixedSize()
                            Image(systemName: "text.magnifyingglass")
                        }
                    }
                    .cortaSecondaryGlassButton()
                    .accessibilityLabel(L10n.text("diagnostics.inspect"))
                    .help(L10n.text("diagnostics.inspect"))
                    .keyboardShortcut("i").accessibilityIdentifier("failures.inspect")
                    Button(L10n.text("failure.jump")) {
                        if let target = selection.current?.id { jump(target) }
                    }
                    .cortaPrimaryGlassButton()
                    .accessibilityIdentifier("failures.jump")
                }
            }
            .padding(.horizontal, CortaDesign.Spacing.section).padding(.vertical, CortaDesign.Spacing.item)
        }
        .background(.regularMaterial)
        .onChange(of: selection.summary.counts) { _, counts in
            AccessibilityNotification.Announcement(counts).post()
        }
    }

    private var hasHistory: Bool {
        selection.summary.panes > selection.summary.unavailable
    }

    private var empty: some View {
        CortaEmptyState(
            symbol: "terminal",
            title: L10n.text(hasHistory ? "failure.empty" : "commandHistory.empty"),
            message: L10n.text("failure.explanation"))
    }

    private var results: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(selection.summary.rows) { row in
                        result(row, selected: row.id == selection.selected)
                    }
                }
                .padding(8)
            }
            .onChange(of: selection.selected, initial: true) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }

    private func result(_ row: RecentFailures.Row, selected: Bool) -> some View {
        Button { jump(row.id) } label: {
            HStack(spacing: 11) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).foregroundStyle(selected ? Color.primary : .red)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: row.breadcrumb)
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text(verbatim: row.status)
                        Text(row.id.failure.endedAt, format: .dateTime.month().day().hour().minute())
                            .monospacedDigit()
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "return").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear,
                        in: RoundedRectangle(cornerRadius: CortaDesign.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.label)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { jump(row.id) }
        .help(row.label)
    }
}
