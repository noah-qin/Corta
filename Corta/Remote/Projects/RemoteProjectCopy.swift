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

import Foundation

/// Comparison with the last known remote contents. The review itself
/// performs no network operation. Activity and content are independent.
nonisolated struct RemoteProjectCopy: Identifiable, Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case unchanged, localChanges, dismissedChanges, unverified
    }

    let id: String
    let path: String
    let content: Content
    let conflict: Bool
    let awaitingApproval: Bool
    let inUse: Bool
    let transferring: Bool

    /// Use only a file that was inspected, and recheck it before revealing
    /// it. Accessing the shared store here would start retention on first use.
    struct LocalFile: Equatable, Sendable {
        let root: URL
        let url: URL
        let stamp: CopyStamp

        var verifiedURL: URL? {
            let parent = url.deletingLastPathComponent()
            guard CopyStamp.directory(root), CopyStamp.directory(parent.deletingLastPathComponent()),
                CopyStamp.directory(parent), CopyStamp(url) == stamp,
                RemoteEditStore.contains(url, in: root) else { return nil }
            return url
        }
    }

    var file: LocalFile?

    var guidance: String? {
        if conflict { return L10n.text("project.helpConflict") }
        if transferring { return L10n.text("project.helpTransfer") }
        if awaitingApproval { return L10n.text("project.helpApproval") }
        switch content {
        case .unverified: return L10n.text("project.helpUnknown")
        case .localChanges, .dismissedChanges: return L10n.text("project.helpLocal")
        case .unchanged: return nil
        }
    }

    var needsReview: Bool {
        content != .unchanged || conflict || awaitingApproval
    }

    var status: String {
        switch content {
        case .unchanged: L10n.text("project.unchanged")
        case .localChanges: L10n.text("project.changed")
        case .dismissedChanges: L10n.text("project.dismissed")
        case .unverified: L10n.text("project.unverified")
        }
    }

    var detail: String {
        var parts: [String] = []
        if conflict { parts.append(L10n.text("project.conflict")) }
        if awaitingApproval { parts.append(L10n.text("project.decision")) }
        if transferring { parts.append(L10n.text("project.transferring")) }
        if inUse { parts.append(L10n.text("project.inUse")) }
        return parts.joined(separator: " · ")
    }
}

extension RemoteEditStore {
    func projectCopy(_ copy: RemoteCopy, scan: Inspection) -> RemoteProjectCopy {
        let id = copy.id
        let conflict = coordinator?.pendingConflicts.contains(where: { $0.id == id }) == true
        let uploading = coordinator?.uploadsInFlight.contains(id) == true
        let active = scan.inUse || opening[id] != nil || coordinator?.watches[id] != nil
            || coordinator?.launchedEditors.contains(id) == true || coordinator?.pendingChecks[id] != nil
            || coordinator?.digestChecks[id] != nil
        return RemoteProjectCopy(
            id: id, path: copy.remotePath, content: scan.content, conflict: conflict,
            awaitingApproval: !conflict && !uploading && coordinator?.hasDecision(id) == true,
            inUse: active, transferring: uploading,
            file: scan.stamp.map { .init(root: rootURL, url: localURL(for: copy), stamp: $0) })
    }
}
