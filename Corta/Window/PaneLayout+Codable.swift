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

nonisolated extension PaneLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case pane, split
    }

    /// Matches the JSON Swift's synthesis used to produce, so older state
    /// still decodes; newer keys are optional.
    private struct PanePayload: Codable {
        var directory: String?
        var presetName: String?
        var isFocused: Bool?
        /// Absent before `#519`, and in state a newer build wrote; both
        /// restore as they always did.
        var remote: PaneRemoteRestore?
        var workspacePaneID: UUID?
        var pendingWorkspaceStart: WorkspacePaneStart?
        var workspaceImport: Bool?
        var workspaceLocalOverride: Bool?

        var slot: WorkspaceSlot? {
            guard workspacePaneID != nil || pendingWorkspaceStart != nil || workspaceImport == true else { return nil }
            return WorkspaceSlot(
                id: workspacePaneID, pending: pendingWorkspaceStart, imported: workspaceImport == true,
                localOverride: pendingWorkspaceStart == nil && workspaceLocalOverride == true)
        }
    }

    private struct SplitPayload: Codable {
        var vertical: Bool
        var position: Double
        var first: PaneLayout
        var second: PaneLayout
    }

    init(from decoder: Decoder) throws {
        guard decoder.codingPath.count <= 2 * PaneLayout.maximumDepth + 10 else {
            throw WorkspaceStore.Failure.invalid
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let pane = try container.decodeIfPresent(PanePayload.self, forKey: .pane) {
            if pane.pendingWorkspaceStart != nil {
                self = .pane(directory: nil, isFocused: pane.isFocused ?? false, workspace: pane.slot)
                return
            }
            // Older saves kept the destination as a preset name even when
            // the target had already been reduced to a launcher.
            self = .pane(
                directory: pane.directory, presetName: pane.remote == nil ? pane.presetName : nil,
                isFocused: pane.isFocused ?? false, remote: pane.remote, workspace: pane.slot)
        } else {
            let split = try container.decode(SplitPayload.self, forKey: .split)
            self = .split(
                vertical: split.vertical, position: split.position, first: split.first,
                second: split.second)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let directory, let presetName, let isFocused, let remote, let slot):
            let live = slot?.pending == nil
            try container.encode(
                PanePayload(
                    directory: live ? directory : nil, presetName: live && remote == nil ? presetName : nil,
                    isFocused: isFocused,
                    remote: live ? remote : nil, workspacePaneID: slot?.id, pendingWorkspaceStart: slot?.pending,
                    workspaceImport: slot?.imported == true ? true : nil,
                    workspaceLocalOverride: live && slot?.localOverride == true ? true : nil),
                forKey: .pane)
        case .split(let vertical, let position, let first, let second):
            try container.encode(
                SplitPayload(vertical: vertical, position: position, first: first, second: second),
                forKey: .split)
        }
    }
}
