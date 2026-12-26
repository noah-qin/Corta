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

/// A shared empty state for utility windows and sidebars. Window commands stay
/// in their toolbar or footer. Only actions specific to the message go here.
struct CortaEmptyState<Actions: View>: View {
    let symbol: String
    let title: String?
    let message: String?
    let busy: Bool
    let actions: Actions

    init(
        symbol: String, title: String? = nil, message: String? = nil, busy: Bool = false,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.busy = busy
        self.actions = actions()
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(compact: false)
            // At short heights keep the action reachable even when a translation wraps.
            ScrollView { content(compact: true) }
                .defaultScrollAnchor(.center, for: .alignment)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(compact: Bool) -> some View {
        VStack(spacing: CortaDesign.Spacing.item) {
            let layout = compact
                ? AnyLayout(HStackLayout(spacing: CortaDesign.Spacing.item))
                : AnyLayout(VStackLayout(spacing: CortaDesign.Spacing.row))
            layout {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                        .font(.system(
                            size: compact ? CortaDesign.Metrics.compactTarget : CortaDesign.Metrics.emptySymbol,
                            weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                if let title {
                    Text(verbatim: title).font(.title3.weight(.semibold))
                }
            }
            if let message {
                Text(verbatim: message).foregroundStyle(.secondary)
            }
            actions
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: CortaDesign.Metrics.emptyTextWidth)
        .padding(.horizontal, CortaDesign.Spacing.section)
        .padding(.vertical, compact ? CortaDesign.Spacing.item : CortaDesign.Spacing.section)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }
}
