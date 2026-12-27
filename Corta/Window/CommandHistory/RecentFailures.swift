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

/// A point-in-time view. The rows hold no panes, sessions or grid data.
/// Moving a tab changes the breadcrumb, never the identity of a result.
struct RecentFailures {
    static let limit = 100

    struct Source: Hashable {
        let pane: UUID
        let generation: Int
        let session: ObjectIdentifier
    }

    struct Target: Hashable {
        let source: Source
        let failure: RecentCommands.Failure
    }

    struct Row: Identifiable, Equatable {
        let id: Target
        let breadcrumb: String

        var status: String { L10n.format("commandHistory.statusFailed", id.failure.status) }
        var time: String {
            id.failure.endedAt.formatted(date: .abbreviated, time: .standard)
        }
        var label: String { [breadcrumb, status, time].joined(separator: ", ") }
    }

    enum Outcome: Equatable {
        case focused, expired, busy, alternate
    }

    private(set) var rows: [Row] = []
    private(set) var failed = 0
    private(set) var interrupted = 0
    private(set) var succeeded = 0
    private(set) var running = 0
    private(set) var unknown = 0
    private(set) var panes = 0
    private(set) var unavailable = 0
    private(set) var limited = false

    var counts: String {
        L10n.format("failure.counts", failed, interrupted, succeeded, running, unknown)
    }

    var coverage: String {
        var notes = [L10n.format("failure.scope", panes, RecentCommands.limit)]
        if unavailable > 0 { notes.append(L10n.format("failure.withoutHistory", unavailable)) }
        if limited { notes.append(L10n.text("failure.limited")) }
        if failed > rows.count { notes.append(L10n.format("failure.shown", rows.count)) }
        return notes.joined(separator: " ")
    }

    var emptyTitle: String {
        if panes == 0 { return L10n.text("failure.noPanes") }
        return L10n.text(panes > unavailable ? "failure.empty" : "commandHistory.empty")
    }

    var emptyMessage: String {
        if panes == 0 { return L10n.text("failure.noPanesDetail") }
        if panes == unavailable { return L10n.text("failure.explanation") }
        var notes: [String] = []
        if unavailable > 0 { notes.append(L10n.format("failure.withoutHistory", unavailable)) }
        if limited { notes.append(L10n.text("failure.limited")) }
        if unknown > 0 { notes.append(L10n.text("failure.explanation")) }
        return notes.isEmpty ? L10n.text("failure.emptyAllSearched") : notes.joined(separator: " ")
    }

    init() {}

    init(panes live: [TerminalPaneViewController]) {
        for pane in live {
            guard let source = Self.source(pane), let session = pane.session else { continue }
            include(session.recentCommands, source: source, breadcrumb: AgentDirectory.breadcrumb(
                for: pane, forFailure: true))
        }
    }

    mutating func include(_ commands: RecentCommands, source: Source, breadcrumb: String) {
        panes += 1
        if !commands.hasHistory { unavailable += 1 }
        if commands.running { running += 1 }
        limited = limited || commands.limited
        failed += commands.failures.count
        interrupted += commands.interrupted
        succeeded += commands.succeeded
        unknown += commands.unknown
        guard !commands.failures.isEmpty else { return }
        rows += commands.failures.map { Row(id: Target(source: source, failure: $0), breadcrumb: breadcrumb) }
        rows.sort { $0.id.failure.endedAt > $1.id.failure.endedAt }
        if rows.count > Self.limit { rows.removeLast(rows.count - Self.limit) }
    }

    static func source(_ pane: TerminalPaneViewController) -> Source? {
        guard !pane.isPrivate, !pane.didTeardown, pane.isOperable, pane.sessionEndedPanel == nil,
              let session = pane.session else { return nil }
        return Source(pane: pane.taskNotifier.paneID,
                      generation: pane.taskNotifier.sessionGeneration, session: ObjectIdentifier(session))
    }

    /// An exact hit must still have a live parent and a live mark. Never
    /// open a workspace or fall back to another pane with a similar name.
    static func jump(to target: Target, in panes: [TerminalPaneViewController]) -> Outcome {
        guard let pane = panes.first(where: { $0.taskNotifier.paneID == target.source.pane }),
              source(pane) == target.source, let session = pane.session,
              let split = pane.splitController, split.panes.contains(where: { $0 === pane }),
              let tab = split.tab, let controller = tab.controller,
              controller.tabs.contains(where: { $0 === tab }), let window = controller.window
        else { return .expired }
        guard !controller.isConfirmingWorkspaceClose, window.attachedSheet == nil else { return .busy }
        guard !session.isAlternateScreenActive else { return .alternate }
        guard session.failureOffset(for: target.failure) != nil else { return .expired }

        if window.isMiniaturized { window.deminiaturize(nil) }
        AgentDirectory.focus(pane)
        // Selecting a tab or unzooming its split can reflow the document.
        // Resolve the row again after that layout, immediately before use.
        guard source(pane) == target.source, controller.selectedTab === tab, split.focusedPane === pane,
              pane.shell.focusFailure(target.failure) else { return .expired }
        return .focused
    }
}
