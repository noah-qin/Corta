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

/// Pin the original window and binding. Looking up the key window on each
/// visit could search a different workspace after a switch.
final class LiveWorkspaceSearch: WorkspaceSearchScope {
    typealias Source = WorkspaceSearch.Source
    private weak var host: TerminalWindowController?
    private let workspace: UUID?

    init?(_ controller: TerminalWindowController) {
        guard controller.window?.isVisible == true, !controller.busyForMerge else { return nil }
        if let id = controller.workspaceID {
            guard controller.workspaceCoordinator?.owner(id) === controller else { return nil }
        }
        host = controller
        workspace = controller.workspaceID
    }

    private var owner: TerminalWindowController? {
        guard let host, !host.busyForMerge, host.window?.isVisible == true else { return nil }
        if let workspace {
            guard host.workspaceCoordinator?.owner(workspace) === host else { return nil }
        } else if host.workspaceID != nil {
            return nil
        }
        return host
    }

    var sources: [Source]? {
        owner?.tabs.flatMap { tab in
            tab.split.panes.map { source(for: $0, in: tab) }
        }
    }

    private func source(for pane: TerminalPaneViewController, in tab: TerminalTab) -> Source {
        let live = !pane.didTeardown && pane.isOperable && pane.sessionEndedPanel == nil
        return Source(tab: tab.id, pane: pane.taskNotifier.paneID, session: live ? pane.session?.id : nil,
                      generation: pane.taskNotifier.sessionGeneration)
    }

    private func resolve(_ target: Source) -> TerminalPaneViewController? {
        guard target.session != nil, let owner,
              let tab = owner.tabs.first(where: { $0.id == target.tab }), tab.controller === owner,
              let pane = tab.split.panes.first(where: { $0.taskNotifier.paneID == target.pane }),
              pane.splitController === tab.split, source(for: pane, in: tab) == target else { return nil }
        return pane
    }

    func isAlternateScreenActive(_ source: Source) -> Bool? {
        resolve(source)?.session?.isAlternateScreenActive
    }

    func snapshot(_ source: Source) -> Grid? {
        resolve(source)?.snapshot()
    }

    func breadcrumb(_ source: Source) -> String {
        guard let pane = resolve(source) else { return "" }
        return AgentDirectory.breadcrumb(for: pane, forFailure: true)
    }

    private func isCurrent(_ row: WorkspaceSearch.Row, query: String) -> Bool {
        guard let grid = snapshot(row.source), !grid.isAlternateScreenActive else { return false }
        return row.hit.resolve(query, in: grid) != nil
    }

    func reveal(_ row: WorkspaceSearch.Row, query: String) -> Bool {
        guard let pane = resolve(row.source), isCurrent(row, query: query) else { return false }
        AgentDirectory.focus(pane)
        if pane.search.bar != nil { pane.search.close() }
        // Selecting a tab can reflow it. Check the live cells again before
        // moving the viewport. Setting a range here never fires copy-on-select.
        guard resolve(row.source) === pane, let split = pane.splitController,
              owner?.selectedTab === split.tab, split.focusedPane === pane,
              let grid = pane.snapshot(), !grid.isAlternateScreenActive,
              let range = row.hit.resolve(query, in: grid) else { return false }
        pane.scrollOffset = range.start.row < 0 ? min(grid.scrollback.count, grid.rows / 2 - range.start.row) : 0
        pane.pointer.setSelection(range, in: grid)
        return true
    }
}
