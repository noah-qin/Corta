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

struct RemoteProjectCopiesView: View {
    let draft: RemoteProjectModel.Draft
    let copies: [RemoteProjectCopy]

    var body: some View {
        let active = copies.filter { $0.needsReview || $0.transferring }.sorted { $0.priority < $1.priority }
        let rest = copies.filter { !$0.needsReview && !$0.transferring }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                let target = (try? draft.fields.target.get())?.displayName ?? draft.fields.host
                Text(verbatim: target + " · " + draft.directory)
                    .lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Text(L10n.text("project.reviewNote")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4).padding(.bottom, 14)
                ForEach(active) { copy in
                    copyRow(copy, expanded: copy.conflict && copy.id == active.first?.id)
                    Divider()
                }
                if !rest.isEmpty {
                    DisclosureGroup(L10n.format("project.unchangedCount", rest.count)) {
                        ForEach(rest) { copy in copyRow(copy) }
                    }
                    .padding(.vertical, 12)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .accessibilityIdentifier("project.copies")
    }

    private func copyRow(_ copy: RemoteProjectCopy, expanded: Bool = false) -> some View {
        let path = SFTPBrowserModel.peerText(copy.path, limit: 4_096)
        let name = WorkspacePathLabel.short(path, under: draft.directory)
        return RemoteCopyDisclosure(copy: copy, path: path, name: name, expanded: expanded)
    }
}

private struct RemoteCopyDisclosure: View {
    let copy: RemoteProjectCopy
    let path: String
    let name: String
    @State private var expanded: Bool
    @State private var stale = false

    init(copy: RemoteProjectCopy, path: String, name: String, expanded: Bool) {
        self.copy = copy
        self.path = path
        self.name = name
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: path).font(.callout.monospaced()).textSelection(.enabled)
                if !copy.detail.isEmpty {
                    Text(verbatim: copy.status).foregroundStyle(.secondary)
                }
                if let guidance = copy.guidance {
                    Text(verbatim: guidance).fixedSize(horizontal: false, vertical: true)
                }
                if stale {
                    Text(L10n.text("project.helpStale")).foregroundStyle(.secondary)
                } else if let file = copy.file, !copy.transferring {
                    Button(L10n.text("sftp.transfer.showInFinder")) {
                        guard let url = file.verifiedURL else { stale = true; return }
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("project.revealCopy")
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 24).padding(.top, 6)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: copy.symbol)
                    .foregroundStyle(copy.indicatorColor)
                    .accessibilityHidden(true)
                Text(verbatim: name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .help(path).accessibilityLabel(path)
                Spacer(minLength: 2)
                Text(verbatim: copy.detail.isEmpty ? copy.status : copy.detail)
                    .foregroundStyle(copy.conflict ? Color.red : Color.secondary)
                    .font(.callout).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 11)
    }
}

private extension RemoteProjectCopy {
    var priority: Int {
        if conflict { return 0 }
        if awaitingApproval || content == .unverified { return 1 }
        return needsReview ? 2 : 3
    }

    var indicatorColor: Color {
        if conflict { return .red }
        if transferring { return .accentColor }
        return needsReview ? .orange : .secondary
    }

    var symbol: String {
        if conflict { return "exclamationmark.triangle.fill" }
        if transferring { return "arrow.up.circle" }
        return needsReview ? "exclamationmark.circle.fill" : "checkmark.circle"
    }
}
