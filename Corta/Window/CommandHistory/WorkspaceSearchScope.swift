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
    private var allWindows = false
    func configure(allWindows: Bool) { self.allWindows = allWindows }

    init?(_ controller: TerminalWindowController) {
        guard !controller.isPrivate, controller.window?.isVisible == true, !controller.busyForMerge else { return nil }
        if let id = controller.workspaceID {
            guard controller.workspaceCoordinator?.owner(id) === controller else { return nil }
        }
        host = controller
        workspace = controller.workspaceID
    }

    private var owner: TerminalWindowController? {
        guard let host, !host.isPrivate, !host.busyForMerge, host.window?.isVisible == true else { return nil }
        if let workspace {
            guard host.workspaceCoordinator?.owner(workspace) === host else { return nil }
        } else if host.workspaceID != nil {
            return nil
        }
        return host
    }

    private var windows: [TerminalWindowController] {
        guard let owner else { return [] }
        guard allWindows else { return [owner] }
        return [owner] + NSApp.windows.compactMap { window -> TerminalWindowController? in
            guard let other = window.windowController as? TerminalWindowController,
                  other !== owner, !other.busyForMerge, !other.isPrivate,
                  window.isVisible || window.isMiniaturized else { return nil }
            if let id = other.workspaceID, other.workspaceCoordinator?.owner(id) !== other { return nil }
            return other
        }.sorted { ($0.tabs.first?.id ?? "") < ($1.tabs.first?.id ?? "") }
    }

    var sources: [Source]? {
        guard owner != nil else { return nil }
        return windows.flatMap { window in
            window.tabs.flatMap { tab in
                tab.split.panes.filter { !$0.isPrivate }.map { source(for: $0, in: tab, window: window) }
            }
        }
    }

    private func source(for pane: TerminalPaneViewController, in tab: TerminalTab,
                        window: TerminalWindowController) -> Source {
        let live = !pane.didTeardown && pane.isOperable && pane.sessionEndedPanel == nil
        return Source(tab: tab.id, pane: pane.taskNotifier.paneID, session: live ? pane.session?.id : nil,
                      generation: pane.taskNotifier.sessionGeneration,
                      window: ObjectIdentifier(window), workspace: window.workspaceID)
    }

    private func resolve(_ target: Source) -> TerminalPaneViewController? {
        guard target.session != nil, let owner = windows.first(where: { ObjectIdentifier($0) == target.window }),
              let tab = owner.tabs.first(where: { $0.id == target.tab }), tab.controller === owner,
              let pane = tab.split.panes.first(where: { $0.taskNotifier.paneID == target.pane }),
              !pane.isPrivate, pane.splitController === tab.split,
              source(for: pane, in: tab, window: owner) == target else { return nil }
        return pane
    }

    func matches(_ source: Source, metadata: String) -> Bool {
        guard let pane = resolve(source), let session = pane.session else { return false }
        return Self.matches(metadata, state: pane.remote.state, localDirectory: session.currentDirectory,
                            program: session.foregroundProcessName)
    }

    /// The pane's state masks stale reports after SSH exits. A remote
    /// launcher also has a local directory, unrelated to the remote one.
    static func matches(
        _ query: String, state: PaneRemoteState, localDirectory: @autoclosure () -> String?, program: String?
    ) -> Bool {
        switch state {
        case .local:
            matches(query, values: [localDirectory(), program])
        case .connected(let key, let directory):
            matches(query, values: [SSHTarget(key: key)?.displayName, directory, program])
        case .remote(let host, let directory, _):
            matches(query, values: [host, directory, program])
        case .remoteUnknown, .unknown:
            matches(query, values: [program])
        }
    }

    static func matches(_ query: String, values: [String?]) -> Bool {
        let fields = values.compactMap { $0 }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            fields.contains { $0.localizedStandardContains(String(word)) }
        }
    }

    func capture(_ source: Source) -> WorkspaceOutput? {
        guard let pair = resolve(source)?.session?.snapshotWithCommands() else { return nil }
        return WorkspaceOutput(pair.grid, records: pair.records)
    }

    func copy(_ row: WorkspaceSearch.Row, query: String) async -> Bool {
        guard let command = row.command, let snapshot = capture(row.source) else { return false }
        let pasteboard = AppPasteboard.clipboard
        let count = pasteboard.changeCount
        guard let text = await snapshot.text(command, hit: row.hit, query: query), !Task.isCancelled,
              count == pasteboard.changeCount, let current = capture(row.source),
              current.resolve(command, hit: row.hit, query: query) != nil else { return false }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.setString(text, forType: .string)
    }

    func isAlternateScreenActive(_ source: Source) -> Bool? {
        resolve(source)?.session?.isAlternateScreenActive
    }

    func snapshot(_ source: Source) -> Grid? {
        resolve(source)?.snapshot()
    }

    func breadcrumb(_ source: Source) -> String {
        guard let pane = resolve(source) else { return "" }
        return Self.breadcrumb(for: pane, in: windows)
    }

    /// The scope is pinned for a page. Derive ordinals from that same
    /// order, so focus changes and private windows cannot renumber hits.
    static func breadcrumb(for pane: TerminalPaneViewController, in windows: [TerminalWindowController]) -> String {
        guard !pane.isPrivate, let owner = pane.splitController?.tab?.controller,
              !owner.isPrivate, windows.contains(where: { $0 === owner }) else { return "" }
        let label = AgentDirectory.breadcrumb(for: pane, forFailure: true)
        guard owner.workspaceName == nil else { return label }
        let ordinary = windows.filter { !$0.isPrivate && $0.workspaceName == nil }
        guard ordinary.count > 1, let index = ordinary.firstIndex(where: { $0 === owner }) else { return label }
        return L10n.format("workspace.ordinaryNumber", index + 1) + " › " + label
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
              split.tab?.controller?.selectedTab === split.tab, split.focusedPane === pane,
              let grid = pane.snapshot(), !grid.isAlternateScreenActive,
              let range = row.hit.resolve(query, in: grid) else { return false }
        pane.scrollOffset = range.start.row < 0 ? min(grid.scrollback.count, grid.rows / 2 - range.start.row) : 0
        pane.pointer.setSelection(range, in: grid)
        return true
    }
}
