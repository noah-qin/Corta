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

/// The diagram is read-only. Its numbered rectangles follow the same
/// leaf order as the rows, independent of the order panes were created.
struct WorkspaceDiagram: View {
    let title: String
    let selected: Bool
    let shape: WorkspaceShape
    let focus: Int
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let box = CGRect(origin: .zero, size: geo.size)
                let frames = shape.frames(in: box)
                ForEach(frames.indices, id: \.self) { index in
                    cell(index, in: frames[index])
                }
            }
            .frame(width: compact ? 70 : 108, height: compact ? 39 : 63)
            if !compact {
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    }
                    Text(verbatim: title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .frame(width: compact ? 70 : 108, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(verbal)
        .help(verbal)
    }

    private var verbal: String {
        var label = [title]
        if selected { label.append(L10n.text("workspace.opensFirst")) }
        label.append(L10n.text("workspace.initial"))
        label.append(L10n.format("workspace.pane", focus + 1))
        return label.joined(separator: ", ")
    }

    private func cell(_ index: Int, in rect: CGRect) -> some View {
        let active = selected && index == focus
        let tint = active ? Color.accentColor : Color.secondary
        return RoundedRectangle(cornerRadius: 7)
            .fill(tint.opacity(active ? 0.16 : 0.08))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(tint.opacity(active ? 0.85 : 0.28), lineWidth: active ? 1.5 : 0.7)
            }
            .overlay {
                if rect.width > 18, rect.height > 15 {
                    Text(verbatim: "\(index + 1)").font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(active ? Color.accentColor : Color.secondary)
                }
            }
            .frame(width: max(1, rect.width - 3), height: max(1, rect.height - 3))
            .position(x: rect.midX, y: rect.midY)
    }
}

struct WorkspaceDiagrams: View {
    let review: WorkspaceReview

    var body: some View {
        let before = review.mode == .update ? review.original : nil
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 18) {
                if let before {
                    VStack(alignment: .leading, spacing: 6) {
                        caption("workspace.before", selected: before.selectedTabIndex)
                        HStack(alignment: .top, spacing: 9) {
                            ForEach(before.tabs.indices, id: \.self) { index in
                                let tab = before.tabs[index]
                                WorkspaceDiagram(
                                    title: tab.displayName(index: index), selected: index == before.selectedTabIndex,
                                    shape: WorkspaceShape(tab.layout),
                                    focus: tab.layout.panes.firstIndex(where: \.isFocused) ?? 0)
                            }
                        }
                    }
                    Image(systemName: "arrow.right").foregroundStyle(.secondary).padding(.top, 45)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if before != nil { caption("workspace.after", selected: review.capture.selected) }
                    HStack(alignment: .top, spacing: 9) {
                        ForEach(review.capture.tabs.indices, id: \.self) { index in
                            let tab = review.capture.tabs[index]
                            WorkspaceDiagram(
                                title: tab.customTitle ?? L10n.format("workspace.tab", index + 1),
                                selected: index == review.capture.selected, shape: tab.shape,
                                focus: tab.panes.firstIndex(where: \.focused) ?? 0)
                        }
                    }
                }
            }
            .padding(.vertical, 5)
        }
        .scrollIndicators(.automatic)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func caption(_ key: String, selected: Int) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: L10n.text(key))
            Text(verbatim: "· " + L10n.format("workspace.tab", selected + 1))
                .foregroundStyle(.secondary)
        }
        .font(.caption.weight(.medium))
    }
}
