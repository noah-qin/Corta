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

/// Only converting an explicit manual open can set startsLocalShell.
/// Restoring an unresolved slot, even one with a usable path, waits.
nonisolated struct WorkspaceSlot: Equatable, Sendable {
    var id: UUID?
    var pending: WorkspacePaneStart?
    var imported = false
    var startsLocalShell = false
    var localOverride = false
}

nonisolated extension WorkspaceLayout {
    var manualLayout: PaneLayout {
        switch self {
        case .pane(let pane):
            return .pane(
                directory: nil, isFocused: pane.isFocused,
                workspace: WorkspaceSlot(
                    id: pane.id, pending: pane.start, startsLocalShell: pane.start.kind == .local))
        case .split(let vertical, let position, let first, let second):
            return .split(
                vertical: vertical, position: position, first: first.manualLayout, second: second.manualLayout)
        }
    }
}

nonisolated extension PaneLayout {
    var requiresMappingFormat: Bool {
        switch self {
        case .pane(_, _, _, _, let slot): slot?.pending?.requiresMappingFormat == true
        case .split(_, _, let first, let second): first.requiresMappingFormat || second.requiresMappingFormat
        }
    }

    var firstWorkspaceSlot: WorkspaceSlot? {
        switch self {
        case .pane(_, _, _, _, let workspace): workspace
        case .split(_, _, let first, _): first.firstWorkspaceSlot
        }
    }
}
