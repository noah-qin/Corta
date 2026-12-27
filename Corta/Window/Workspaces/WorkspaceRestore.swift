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

import AppKit
import CortaTerminal

/// Check all claimants together before creating any window. A group
/// claiming two IDs conflicts with both, regardless of restoration order.
nonisolated enum WorkspaceRestore {
    struct Group {
        var states: [WindowState]
        var workspaceID: UUID?
    }

    static func resolve(
        _ groups: [[WindowState]], in library: WorkspaceStore.Snapshot, live: Set<UUID>
    ) -> [Group] {
        let claims = groups.map { Set($0.compactMap(\.workspaceID)) }
        let counts = Dictionary(grouping: claims.flatMap { $0 }, by: { $0 })
        return zip(groups, claims).map { states, ids in
            let record: Workspace?
            if ids.count == 1, let id = ids.first, counts[id]?.count == 1, !live.contains(id),
                states.allSatisfy({ $0.workspaceID == id }) {
                record = library[id]
                if record == nil, !library.canRejectMissingClaims {
                    return Group(
                        states: resolved(states, against: nil, keepUnknownIDs: true),
                        workspaceID: id)
                }
            } else {
                record = nil
            }
            return Group(states: resolved(states, against: record), workspaceID: record?.id)
        }
    }

    private static func resolved(
        _ states: [WindowState], against record: Workspace?, keepUnknownIDs: Bool = false
    ) -> [WindowState] {
        let tabs = Set(record?.tabs.map(\.id) ?? [])
        let panes = Set(record?.panes.map(\.id) ?? [])
        let tabCounts = Dictionary(grouping: states.compactMap(\.workspaceTabID), by: { $0 })
        let paneCounts = Dictionary(grouping: states.flatMap { $0.layout.workspacePaneIDs }, by: { $0 })
        return states.map { saved in
            var state = saved
            state.workspaceID = record?.id ?? (keepUnknownIDs ? saved.workspaceID : nil)
            if let id = state.workspaceTabID, tabCounts[id]?.count != 1
                || (!keepUnknownIDs && !tabs.contains(id))
            {
                state.workspaceTabID = nil
            }
            state.layout = saved.layout.mapPanes { leaf in
                guard case .pane(let path, let preset, let focused, let remote, var slot) = leaf else { return leaf }
                if let id = slot?.id, paneCounts[id]?.count != 1 || (!keepUnknownIDs && !panes.contains(id)) {
                    slot?.id = nil
                }
                if slot?.id == nil { slot?.localOverride = false }
                if slot?.id == nil, slot?.pending == nil, slot?.imported != true { slot = nil }
                return .pane(
                    directory: path, presetName: preset, isFocused: focused, remote: remote, workspace: slot)
            }
            return state
        }
    }
}

nonisolated extension PaneLayout {
    var workspacePaneIDs: [UUID] {
        switch self {
        case .pane(_, _, _, _, let slot): slot?.id.map { [$0] } ?? []
        case .split(_, _, let first, let second): first.workspacePaneIDs + second.workspacePaneIDs
        }
    }

    /// Order is the split tree's leaf order, independent of child controller
    /// creation order (which differs for nested splits and moves).
    func mapPanes(_ transform: (PaneLayout) -> PaneLayout) -> PaneLayout {
        switch self {
        case .pane: return transform(self)
        case .split(let vertical, let position, let first, let second):
            return .split(
                vertical: vertical, position: position,
                first: first.mapPanes(transform), second: second.mapPanes(transform))
        }
    }

    var withoutWorkspace: PaneLayout {
        mapPanes { pane in
            guard case .pane(let path, let preset, let focused, let remote, _) = pane else { return pane }
            return .pane(directory: path, presetName: preset, isFocused: focused, remote: remote)
        }
    }
}

extension TerminalPaneViewController {
    func capturedLeaf(focused: Bool) -> PaneLayout {
        let pending = pendingWorkspaceStart
        let hasSlot = workspacePaneID != nil || pending != nil || isWorkspaceImport
        let slot = hasSlot ? WorkspaceSlot(
            id: workspacePaneID, pending: pending, imported: isWorkspaceImport,
            localOverride: workspaceLocalOverride && pending == nil) : nil
        if pending != nil { return .pane(directory: nil, isFocused: focused, workspace: slot) }
        // The connect sheet names its temporary preset after the destination.
        // Only a configured preset has a name we can look up on relaunch.
        let remote = restorableRemote
        return .pane(
            directory: session?.workingDirectory ?? inheritedWorkingDirectory,
            presetName: remote == nil ? preset?.name : nil, isFocused: focused, remote: remote, workspace: slot)
    }
}

extension SplitViewController {
    var panesInLayoutOrder: [TerminalPaneViewController] {
        if let panesBeforeZoom { return panesBeforeZoom }
        return tree.leaves.compactMap { pane(forLeaf: $0) }
    }
}
