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

import CortaTerminal
import Foundation
import Observation

/// The command palette's state and filtering, as `CommandPaletteView`
/// binds to it.
///
/// It owns no command list of its own — it filters `TerminalCommand
/// .allCases`, the same table the menus and the keybindings read, so a
/// command added there appears here for free. Running a command goes through
/// `onRun`, set by `CommandPaletteController` to close the panel and dispatch
/// through the responder chain (`NSApp.sendAction`) exactly the way a menu
/// item does — the model itself knows nothing about `NSApp` or windows.
@MainActor
@Observable
final class CommandPaletteModel {
    /// A group heading or a command. Headings are non-selectable and skipped
    /// by the arrow keys, so the list reads as sections without the
    /// selection ever landing on one.
    ///
    /// A command run recently is listed twice while browsing — under Recent
    /// and in its group — so a row's identity is its section as well as its
    /// command. Keyed by command alone, the two rows shared one SwiftUI id,
    /// both lit up, and stepping down onto the second jumped back to the
    /// first: the arrow keys could never get past it.
    enum Row: Identifiable, Equatable {
        case header(String)
        case agent(AgentDirectory.Entry)
        case workspace(WorkspaceItem)
        case paneMoveTarget(PaneMoveTarget)
        case agentPaneTarget(AgentPaneTarget)
        case command(TerminalCommand, recent: Bool, shortcut: String, enabled: Bool)

        var id: String {
            switch self {
            case .workspace(let item): "workspace-" + item.id.uuidString
            case .agent(let entry): "agent-" + entry.id.uuidString
            case .paneMoveTarget(let target): "move-pane-" + target.id
            case .agentPaneTarget(let target): "send-to-pane-" + target.id.uuidString
            case .header(let title): "header-\(title)"
            case .command(let command, let recent, _, _):
                (recent ? "recent-" : "command-") + command.rawValue
            }
        }

        var selectable: Bool {
            switch self {
            case .header: false
            case .workspace, .agent, .paneMoveTarget, .agentPaneTarget: true
            case .command(_, _, _, let enabled): enabled
            }
        }

        var command: TerminalCommand? {
            if case .command(let command, _, _, _) = self { command } else { nil }
        }
    }

    /// A tab Move Pane to Tab can name: by id, since the palette may outlive
    /// the tab's place in the strip.
    struct PaneMoveTarget: Equatable {
        var id: String
        var title: String
    }

    struct AgentPaneTarget: Equatable {
        let id: UUID
        let title: String
    }

    private var agentPaneTargets: [AgentPaneTarget]?
    var onPickAgentPane: ((UUID) -> Void)?

    func pickAgentPane(_ targets: [AgentPaneTarget]) {
        agentPaneTargets = targets
        reset()
    }

    func clearAgentPanePicker() {
        guard agentPaneTargets != nil else { return }
        agentPaneTargets = nil
        onPickAgentPane = nil
        reset()
    }

    /// Rebuilds `rows`, once per change rather than once per read: the view,
    /// the selection check and the arrow keys all read them.
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            // A new query starts at its best match, and an emptied one at
            // the top — not wherever the last list's selection happens to
            // recur further down.
            invalidWorkspaceSelection = false
            selectedRowID = nil
            rebuildRows()
        }
    }
    /// What the list shows, kept in step with `query` and the recents.
    private(set) var rows: [Row] = []
    /// The selected row's `id`, not its command, for the reason `Row` gives.
    private(set) var selectedRowID: String?
    private(set) var previewPaneID: UUID?
    private(set) var previewGeneration = 0
    private(set) var agentPreview: [String] = []
    var onRun: ((TerminalCommand) -> Void)?
    var onAgent: ((UUID) -> Void)?
    var onWorkspace: ((WorkspaceItem) -> Void)?
    var onWorkspaceMatches: (([WorkspaceItem]) -> Void)?
    var workspaces: [WorkspaceItem] = []
    var unavailable = Set<UUID>()
    private var invalidWorkspaceSelection = false
    var onMovePane: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    var selectedCommand: TerminalCommand? {
        selectedRowID.flatMap { id in rows.first { $0.id == id } }?.command
    }

    /// The commands run from the palette, most recent first, deduplicated.
    ///
    /// In memory and for this launch only — deliberately not a config-file
    /// key. The config file is the user's settings, and a most-recently-used
    /// list is neither a setting nor something anyone would hand-edit; a key
    /// for it would be a key `docs/CONFIGURATION.md` has to document and
    /// nobody would ever set.
    private var recentCommands: [TerminalCommand] = []

    private static let recentLimit = 5
    private let agentEntries: () -> [AgentDirectory.Entry]
    private let waitingScreen: (UUID) -> Grid.VisibleScreen?
    private let canJumpToNextWaitingPane: () -> Bool
    private let paneMoveTargets: () -> [PaneMoveTarget]
    /// Whether a command would do anything where it would be sent — the
    /// window the palette opened over — as its menu item's validation says.
    /// Set by the controller; a disabled row cannot be chosen.
    var isCommandAvailable: (TerminalCommand) -> Bool = { _ in true }
    /// Filled when the palette opens. Agent updates rebuild the agent
    /// section from this instead of validating every command again.
    private var cachedCommandAvailability: [TerminalCommand: Bool]?

    init(
        agents: @escaping () -> [AgentDirectory.Entry] = { AgentDirectory.entries },
        canJumpToNextWaitingPane: @escaping () -> Bool = { AgentDirectory.canJumpToNextWaitingPane },
        paneMoveTargets: @escaping () -> [PaneMoveTarget] = { AppDelegate.paneMoveTargets() },
        waitingScreen: @escaping (UUID) -> Grid.VisibleScreen? = { AgentDirectory.waitingScreen(for: $0) }
    ) {
        agentEntries = agents
        self.waitingScreen = waitingScreen
        self.canJumpToNextWaitingPane = canJumpToNextWaitingPane
        self.paneMoveTargets = paneMoveTargets
        rebuildRows()
    }

    func clearSelection() {
        invalidWorkspaceSelection = false
        selectedRowID = nil
        refreshAgentPreview()
    }

    /// Re-opened with a clean query and the top row selected — a palette
    /// remembered from last time it closed would show a stale filter. Also
    /// where a rebind made since the last opening reaches the shortcuts.
    /// Command availability is read once here: a later agent update must
    /// not validate every menu item again.
    func reset() {
        clearSelection()
        cacheCommandAvailability()
        if query.isEmpty { rebuildRows() } else { query = "" }
    }

    /// One pass over the commands the palette lists. `reset` is the opener.
    private func cacheCommandAvailability() {
        var cache: [TerminalCommand: Bool] = [:]
        cache.reserveCapacity(TerminalCommand.allCases.count)
        for command in TerminalCommand.allCases where command.isOfferedInPalette {
            cache[command] = isCommandAvailable(command)
        }
        cachedCommandAvailability = cache
    }

    /// If the current selection fell out of `rows` (the query changed
    /// underneath it), lands on the first command row instead of leaving the
    /// selection on nothing, or on a row that no longer exists.
    func selectFirstIfNeeded() {
        guard !invalidWorkspaceSelection else { return }
        if let selectedRowID, rows.contains(where: { $0.id == selectedRowID && $0.selectable }) { return }
        // A command, never an agent, by default: Enter keeps meaning "run",
        // not "jump to whichever pane happens to have an agent".
        selectedRowID = (rows.first { $0.command != nil && $0.selectable } ?? rows.first { $0.selectable })?.id
    }

    /// Subsequence matching, which is what people mean by "fuzzy" here:
    /// `spr` finds "Split Pane Right". Ranked so that a match on consecutive
    /// characters, or one starting at a word boundary, beats a scattered one.
    func rebuildRows(changedPane: UUID? = nil) {
        if let agentPaneTargets {
            let matches = agentPaneTargets.filter {
                query.isEmpty || Self.score($0.title.lowercased(), query: query.lowercased()) != nil
            }
            rows = [.header(L10n.text("commandPalette.chooseAgentPane"))] + matches.map { .agentPaneTarget($0) }
            selectFirstIfNeeded()
            refreshAgentPreview()
            return
        }
        let selectedWorkspace = selectedRowID?.hasPrefix("workspace-") == true
        let shortcuts = ConfigurationStore.shared.configuration.keybindings
        func row(_ command: TerminalCommand, recent: Bool = false) -> Row {
            .command(command, recent: recent, shortcut: shortcuts.displayText(for: command) ?? "",
                     enabled: commandIsEnabled(command))
        }
        rows =
            query.isEmpty
            ? browsingRows(row: row) : searchRows(matching: query.lowercased(), row: row)
        insertWorkspaces()
        if selectedWorkspace, !rows.contains(where: { $0.id == selectedRowID }) {
            selectedRowID = nil
            invalidWorkspaceSelection = true
        }
        let agents = agentEntries().filter {
            query.isEmpty || Self.score($0.title.lowercased(), query: query.lowercased()) != nil
        }
        if !agents.isEmpty {
            // Listed first while browsing; under a query, below the commands it
            // matched, since a long pane title matches most short queries.
            let section = [Row.header(L10n.text("agent.list"))] + agents.map { .agent($0) }
            rows = query.isEmpty ? section + rows : rows + section
        }
        rows += paneMoveRows()
        selectFirstIfNeeded()
        refreshAgentPreview(changedPane: changedPane)
    }

    private func insertWorkspaces() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            onWorkspaceMatches?([])
            return
        }
        let matches = workspaces.filter { $0.matches(term) }
        onWorkspaceMatches?(matches)
        guard !matches.isEmpty else { return }
        let section = matches.map(Row.workspace)
        rows += [.header(L10n.text("workspace.group"))] + section
        if selectedRowID == nil, !invalidWorkspaceSelection,
            let exact = matches.first(where: { $0.record.name.caseInsensitiveCompare(term) == .orderedSame }) {
            selectedRowID = Row.workspace(exact).id
        }
    }

    func workspacesChanged(_ items: [WorkspaceItem]) {
        workspaces = items
        for command in TerminalCommand.workspaceCommands {
            cachedCommandAvailability?[command] = isCommandAvailable(command)
        }
        rebuildRows()
    }

    /// Replaces the agent rows and leaves every command row as it was.
    /// Availability was cached when the palette opened; only whether the
    /// next-waiting command can jump is read again, and that does not
    /// snapshot a session.
    func rebuildAgentSection(changedPane: UUID? = nil) {
        if agentPaneTargets != nil {
            rebuildRows(changedPane: changedPane)
            return
        }
        let heading = L10n.text("agent.list")
        var kept = rows.filter { row in
            switch row {
            case .agent: false
            case .header(let title): title != heading
            default: true
            }
        }
        kept = kept.map { row in
            guard case .command(let command, let recent, let shortcut, _) = row,
                command == .nextWaitingPane
            else { return row }
            return .command(command, recent: recent, shortcut: shortcut, enabled: commandIsEnabled(command))
        }
        let agents = agentEntries().filter {
            query.isEmpty || Self.score($0.title.lowercased(), query: query.lowercased()) != nil
        }
        let section = agents.isEmpty ? [] : [Row.header(heading)] + agents.map { Row.agent($0) }
        rows = insertingAgents(section, into: kept)
        selectFirstIfNeeded()
        refreshAgentPreview(changedPane: changedPane)
    }

    private func commandIsEnabled(_ command: TerminalCommand) -> Bool {
        // The menu check for this command is whether anyone is waiting, which
        // changes while the palette is open. The cached copy would stay false
        // from the moment it was opened over an empty queue.
        if command == .nextWaitingPane { return canJumpToNextWaitingPane() }
        return cachedCommandAvailability?[command] ?? isCommandAvailable(command)
    }

    private func insertingAgents(_ section: [Row], into kept: [Row]) -> [Row] {
        guard !section.isEmpty else { return kept }
        if query.isEmpty { return section + kept }
        let moveHeading = L10n.text("menu.movePaneToTab")
        guard let index = kept.firstIndex(where: {
            if case .header(let title) = $0 { return title == moveHeading }
            return false
        }) else { return kept + section }
        return Array(kept[..<index]) + section + Array(kept[index...])
    }

    /// The other tabs, last, under Move Pane to Tab: choosing one is a command
    /// with a tab in it, which the fixed table has no row for.
    private func paneMoveRows() -> [Row] {
        let heading = L10n.text("menu.movePaneToTab")
        let targets = paneMoveTargets().filter {
            query.isEmpty || Self.score((heading + " " + $0.title).lowercased(), query: query.lowercased()) != nil
        }
        return targets.isEmpty ? [] : [.header(heading)] + targets.map { .paneMoveTarget($0) }
    }
}

extension CommandPaletteModel {
    /// With no query: what was used recently, then every command under its
    /// group heading. Recents first because the single most likely next
    /// command is one of the last few — and it is the only ordering that
    /// gets shorter with use rather than longer.
    private func browsingRows(row: (TerminalCommand, Bool) -> Row) -> [Row] {
        var rows: [Row] = []
        let recents = recentCommands.filter(\.isOfferedInPalette).prefix(Self.recentLimit)
        if !recents.isEmpty {
            rows.append(.header(L10n.text("commandPalette.category.recent")))
            rows.append(contentsOf: recents.map { row($0, true) })
        }
        for category in CommandCategory.allCases {
            let commands = TerminalCommand.allCases
                .filter { $0.category == category && $0.isOfferedInPalette }
                .sorted { $0.paletteRank < $1.paletteRank }
            guard !commands.isEmpty else { continue }
            rows.append(.header(category.title))
            rows.append(contentsOf: commands.map { row($0, false) })
        }
        return rows
    }

    /// With a query: one flat ranked list, no headings. A search result is
    /// already ordered by how well it matched, and grouping would fight that
    /// ordering for the sake of a structure the user has stopped browsing.
    ///
    /// The title ranks first; the command's config name (`split-right`,
    /// English whatever the interface language) and its group's name also
    /// match, a step below, so "pane" finds every pane command and an
    /// English abbreviation works in a localized interface.
    private func searchRows(matching query: String, row: (TerminalCommand, Bool) -> Row) -> [Row] {
        let categoryTitles = Dictionary(
            uniqueKeysWithValues: CommandCategory.allCases.map { ($0, $0.title.lowercased()) })
        struct Match {
            var command: TerminalCommand
            var onTitle: Bool
            var score: Int
        }
        return TerminalCommand.allCases.filter(\.isOfferedInPalette)
            .compactMap { command -> Match? in
                let onTitle = Self.score(command.title.lowercased(), query: query)
                // Only when the title missed: most keystrokes need none of it.
                guard
                    let score = onTitle
                        ?? [
                            command.rawValue,
                            String(command.rawValue.map { $0 == "-" ? " " : $0 }),
                            categoryTitles[command.category] ?? "",
                        ].compactMap({ Self.score($0, query: query) }).max()
                else { return nil }
                // A recently used command wins a tie against one that has
                // never been run, which is the same argument as the recents
                // section, applied inside the ranking.
                let recency =
                    recentCommands.firstIndex(of: command)
                    .map { Self.recentLimit - $0 } ?? 0
                return Match(command: command, onTitle: onTitle != nil, score: score + recency)
            }
            // A title match leads whatever the scores: they grow with the
            // query, so no fixed penalty could keep the two apart.
            .sorted { ($0.onTitle ? 1 : 0, $0.score) > ($1.onTitle ? 1 : 0, $1.score) }
            .map { row($0.command, false) }
    }

    /// Pure, and deliberately not `@MainActor`: the ranking is the part worth
    /// testing, and a scoring function that needs a window to run is one
    /// nobody tests.
    nonisolated static func score(_ candidate: String, query: String) -> Int? {
        var score = 0
        var previousIndex: Int?
        var searchIndex = candidate.startIndex
        let characters = Array(candidate)
        for character in query {
            guard let found = candidate[searchIndex...].firstIndex(of: character) else {
                return nil
            }
            let offset = candidate.distance(from: candidate.startIndex, to: found)
            // Adjacent to the previous match, or at the start of a word:
            // both are what a person is picturing when they type an
            // abbreviation.
            if previousIndex == offset - 1 { score += 3 }
            if offset == 0 || characters[offset - 1] == " " { score += 2 }
            previousIndex = offset
            searchIndex = candidate.index(after: found)
        }
        // Shorter titles win ties: "Copy" should beat "Copy on Select".
        return score * 100 - candidate.count
    }

    /// Steps to the next *command* row, stepping over headings rather than
    /// selecting them — a heading is a label, and an arrow key that lands on
    /// one leaves Return with nothing to run.
    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        var index = selectedRowID.flatMap { id in rows.firstIndex { $0.id == id } } ?? -1
        var remaining = abs(delta)
        let step = delta > 0 ? 1 : -1
        while remaining > 0 {
            var next = index + step
            while next >= 0, next < rows.count, !rows[next].selectable { next += step }
            guard next >= 0, next < rows.count else { break }
            index = next
            remaining -= 1
        }
        guard index >= 0, index < rows.count, rows[index].selectable else { return }
        invalidWorkspaceSelection = false
        selectedRowID = rows[index].id
        refreshAgentPreview()
    }

    func select(_ row: Row) {
        guard row.selectable else { return }
        invalidWorkspaceSelection = false
        selectedRowID = row.id
        refreshAgentPreview()
    }

    func run(_ row: Row) {
        guard row.selectable, rows.contains(row) else { return }
        select(row)
        runSelected()
    }

    func runSelected() {
        guard let row = rows.first(where: { $0.id == selectedRowID && $0.selectable }) else { return }
        switch row {
        case .workspace(let item):
            onWorkspace?(item)
        case .agent(let entry):
            onAgent?(entry.id)
        case .paneMoveTarget(let target):
            onMovePane?(target.id)
        case .agentPaneTarget(let target):
            onPickAgentPane?(target.id)
        case .command(let command, _, _, _):
            recentCommands.removeAll { $0 == command }
            recentCommands.insert(command, at: 0)
            onRun?(command)
        case .header:
            break
        }
    }

    func dismiss() {
        onDismiss?()
    }
}

extension CommandPaletteModel {
    func refreshAgentPreview(changedPane: UUID? = nil) {
        let paneID: UUID?
        if case .agent(let entry) = rows.first(where: { $0.id == selectedRowID }),
           entry.waitingSince != nil {
            paneID = entry.id
        } else {
            paneID = nil
        }
        guard paneID != previewPaneID || (paneID != nil && paneID == changedPane) else { return }
        previewPaneID = paneID
        previewGeneration &+= 1
        let lines = paneID.flatMap(waitingScreen).map(AgentScreenPreview.lines(in:)) ?? []
        applyAgentPreview(lines, generation: previewGeneration)
    }

    func applyAgentPreview(_ lines: [String], generation: Int) {
        guard generation == previewGeneration, agentPreview != lines else { return }
        agentPreview = lines
    }
}
