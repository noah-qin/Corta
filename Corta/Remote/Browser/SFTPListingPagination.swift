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

struct SFTPListingPagination: View {
    let model: SFTPBrowserModel

    var body: some View {
        HStack(spacing: 4) {
            Button {
                model.showListingPage(model.listingPage - 1)
            } label: {
                Label(L10n.text("sftp.page.previous"), systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
            }
            .help(L10n.text("sftp.page.previous"))
            .disabled(model.listingPage == 0)

            Menu {
                ForEach(0..<model.listingPageCount, id: \.self) { page in
                    Button {
                        model.showListingPage(page)
                    } label: {
                        Text(page + 1, format: .number)
                    }
                    .disabled(page == model.listingPage)
                }
            } label: {
                Text(L10n.format("sftp.page.count", model.listingPage + 1, model.listingPageCount))
                    .monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                model.showListingPage(model.listingPage + 1)
            } label: {
                Label(L10n.text("sftp.page.next"), systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
            }
            .help(L10n.text("sftp.page.next"))
            .disabled(model.listingPage == model.listingPageCount - 1)
        }
        .buttonStyle(.borderless)
        .disabled(model.isLoading || model.appliedFilter != model.filterText)
    }
}

extension SFTPBrowserView {
    func openFilter() {
        editingPath = false
        showingFilter = true
        filterFocused = true
    }

    private func closeFilter() {
        model.filterDirectory("")
        showingFilter = false
    }

    var directoryFilter: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.text("sftp.filter.title"),
                      text: Binding(get: { model.filterText }, set: { model.filterDirectory($0) }))
                .textFieldStyle(.plain)
                .focused($filterFocused)
                .onAppear { filterFocused = true }
                .onExitCommand { closeFilter() }
                .accessibilityIdentifier("sftp-directory-filter")
            Button { closeFilter() } label: {
                Label(L10n.text("common.close"), systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    // MARK: - Status line

    var statusBar: some View {
        HStack(spacing: 6) {
            Text(L10n.format(
                model.appliedFilter.isEmpty ? "ui.sftp.itemCount" : "sftp.filter.matches", model.entries.count))
            if model.hiddenEntryCount > 0 {
                Text(verbatim: "·")
                Text(L10n.format("sftp.status.hidden", model.hiddenEntryCount))
            }
            #if DEBUG
            if model.isDevelopmentPreview { Text(verbatim: "· DEBUG").help(L10n.text("ui.demo.hint")) }
            #endif
            if model.listingPageCount > 1 { SFTPListingPagination(model: model) }
            Spacer()
            volumeText
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var volumeText: some View {
        switch model.volumeStatus {
        case .unknown:
            EmptyView()
        case .unsupported:
            Text(L10n.text("sftp.volume.unavailable"))
        case .available(let free, _):
            // Whose space it is, said: the local disk is not the question here.
            Text(L10n.format("sftp.volume.freeRemote", SFTPBrowserModel.formattedByteCount(free)))
        }
    }
}
