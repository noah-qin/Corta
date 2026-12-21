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

struct WorkspaceDetails: View {
    let item: WorkspaceItem
    let readOnly: Bool
    let act: (WorkspaceBrowser.Intent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button { act(.back) } label: {
                    Label(L10n.text("settings.toolbar.back"), systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .buttonStyle(.glass)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.record.name).font(.headline)
                        .lineLimit(1).truncationMode(.middle).help(item.record.name)
                    Text(verbatim: L10n.format("workspace.counts", item.record.tabs.count, item.record.panes.count))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    WorkspaceEditActions(item: item, readOnly: readOnly, act: act)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L10n.format("workspace.more", item.record.name))
                .disabled(readOnly)
                Button(L10n.text("common.close")) { act(.dismiss) }.buttonStyle(.glass)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(item.record.tabs.indices, id: \.self) { index in
                        if index != 0 { Divider() }
                        let tab = item.record.tabs[index]
                        HStack(alignment: .top, spacing: 18) {
                            WorkspaceDiagram(
                                title: tab.displayName(index: index), selected: index == item.record.selectedTabIndex,
                                shape: WorkspaceShape(tab.layout),
                                focus: tab.layout.panes.firstIndex(where: \.isFocused) ?? 0)
                            VStack(alignment: .leading, spacing: 11) {
                                ForEach(tab.layout.panes.indices, id: \.self) { index in
                                    start(tab.layout.panes[index], index: index)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    private func start(_ pane: WorkspacePane, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: L10n.format("workspace.pane", index + 1))
                Text(verbatim: pane.start.kind.workspaceLabel).foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.medium))
            if pane.start.kind.isManual {
                Text(verbatim: L10n.text(pane.start.directory == nil ? "workspace.noFallback" : "workspace.fallback"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let path = pane.start.directory {
                Text(verbatim: path).font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
