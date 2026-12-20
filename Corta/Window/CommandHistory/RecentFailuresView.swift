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

struct RecentFailuresView: View {
    let selection: FailureSelection
    let refresh: () -> Void
    let jump: (RecentFailures.Target) -> Void

    var body: some View {
        VStack(spacing: 0) {
            DisclosureGroup {
                Text(verbatim: selection.summary.coverage)
                    .font(.callout).foregroundStyle(.secondary)
            } label: {
                Text(verbatim: selection.summary.counts)
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18).padding(.vertical, 14)
            if let notice = selection.notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.primary)
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(.orange.opacity(0.12), in: .rect(cornerRadius: 10))
                    .padding(.horizontal, 16).padding(.bottom, 10)
                    .accessibilityIdentifier("failures.notice")
            }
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
                .buttonStyle(.glass)
                .keyboardShortcut("r").accessibilityIdentifier("failures.refresh")
                Spacer()
                Button(L10n.text("failure.jump")) {
                    if let target = selection.current?.id { jump(target) }
                }
                .buttonStyle(.glassProminent)
                .disabled(selection.current == nil)
                .accessibilityIdentifier("failures.jump")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .background(.regularMaterial)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: L10n.text("failure.empty"))
                .font(.title3.weight(.semibold))
            Text(verbatim: L10n.text("failure.explanation"))
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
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
                        Text(verbatim: row.time).monospacedDigit()
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "return").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear,
                        in: RoundedRectangle(cornerRadius: 9))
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
