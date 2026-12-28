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
import CoreText
import CortaTerminal
import Observation

/// Cached command history and lightweight filters for the history window.
@MainActor
@Observable
final class CommandHistoryModel {
    enum ExitFilter: Int, CaseIterable, Identifiable {
        case any, succeeded, failed
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .any: return L10n.text("commandHistory.exitAny")
            case .succeeded: return L10n.text("commandHistory.exitSucceeded")
            case .failed: return L10n.text("commandHistory.exitFailed")
            }
        }
    }

    /// Scope records by the machine they ran on. `CommandRecord.host`
    /// is set for a command begun while the pane referred to a remote host
    /// (`Performer+ShellIntegration.swift`), so "this host" and "local" are
    /// a real question the records can answer, not a guess from text.
    enum HostScope: Hashable {
        case any, local
        case host(String)
    }

    /// A formatted row retained until the session snapshot changes.
    struct Row: Identifiable, Equatable {
        let id: Int
        let statusSymbolName: String
        let statusDescription: String
        let timestamp: String
        let directoryText: String
        let directoryTooltip: String?
        /// The command as typed, recovered from the grid — `nil` once its
        /// prompt line has left the scrollback, which is also when Fill
        /// and Run stop being offered.
        let commandText: String?
        let canFillOrRun: Bool
        let accessibilityLabel: String
    }

    weak var pane: TerminalPaneViewController? {
        didSet {
            shownCommandWidths = [:]
            historyRows.removeAll()
            snapshotStamp = []
            refresh()
        }
    }
    var directoryOnly = false
    var projectOnly = false
    var exitFilter: ExitFilter = .any
    var hostScope: HostScope = .any
    /// A history you cannot search by what was typed is a list of
    /// timestamps. Case-insensitive substring over the recovered
    /// command text; a record whose text is gone from the scrollback
    /// cannot match a non-empty query and is left out of the results.
    var query: String = ""
    /// Set by `CommandHistoryController`; called when an action (Find,
    /// successful Fill or Run) wants the window to close, same moment the
    /// AppKit version called `window?.close()` directly.
    var onDismiss: (() -> Void)?
    /// Latest feedback produced by `run(id:shown:)` / `fill(id:)`, useful
    /// for tests and inline inspection without coupling to toast layers.
    private(set) var lastNotice: String?

    enum RunOutcome: Equatable {
        case unavailable, failed, ran, filledForReview
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var noPaneMessage: String? {
        pane?.session == nil ? L10n.text("commandHistory.noPane") : nil
    }

    @ObservationIgnored private let projectRoot: @Sendable (String) -> String?

    init(
        projectRoot: @escaping @Sendable (String) -> String? = {
            DirectoryHistory.projectRoot(for: $0)
        }
    ) {
        self.projectRoot = projectRoot
    }

    private(set) var knownHosts: [String] = []
    var hasRecords: Bool { !cachedRecords.isEmpty }
    private var cachedRecords: [CommandRecord] = []
    private var cachedRows: [Row] = []
    private var currentDirectory: String?
    private var projectRoots: [String: String] = [:]
    @ObservationIgnored private var snapshotStamp: [UInt64] = []
    @ObservationIgnored private var historyRows: [Int: (CommandRecord, Row)] = [:]
    @ObservationIgnored private var historyIdentity: UUID?
    @ObservationIgnored private var historyOldestRow = 0
    /// Each row's command text as laid out, by record id: what Run compares
    /// the command's own width against. Not observed — the view reports it
    /// while drawing.
    @ObservationIgnored private var shownCommandWidths: [Int: CGFloat] = [:]

    /// Rebuild formatted rows only when the session changes, never from a body getter.
    func refresh() {
        guard let session = pane?.session else {
            cachedRecords = []
            cachedRows = []
            knownHosts = []
            currentDirectory = nil
            snapshotStamp = []
            historyRows.removeAll()
            historyIdentity = nil
            return
        }
        let records = session.commandRecords.records(inDirectory: nil)
        let grid = session.snapshot()
        refresh(records: records, grid: grid, directory: session.workingDirectory)
    }

    func refresh(records: [CommandRecord], grid: Grid, directory: String?) {
        let stamp =
            [
                grid.linesGeneration, UInt64(grid.scrollback.totalPushed),
                UInt64(grid.scrollback.count),
            ]
            + (0..<grid.rows).map { grid.lineRevision($0) }
        if currentDirectory != directory { currentDirectory = directory }
        let identity = grid.scrollback.contentIdentity
        let recordsChanged = records != cachedRecords
        guard recordsChanged || stamp != snapshotStamp || historyIdentity != identity else { return }

        let oldestRow = grid.scrollback.totalPushed - grid.scrollback.count
        if historyIdentity != identity || oldestRow < historyOldestRow { historyRows.removeAll() }
        historyIdentity = identity
        let screenTop = grid.scrollback.totalPushed
        let rows = records.map { record in
            // The command's input has fully scrolled off the screen. Keep
            // its formatted row until the record changes or its text expires.
            let end = record.outputStartRow ?? record.endRow
            let isHistorical = end.map { $0 <= screenTop } ?? false
            if isHistorical, let (prior, row) = historyRows[record.id], prior == record,
                max(record.promptRow, oldestRow) == max(record.promptRow, historyOldestRow)
                    || (end ?? Int.max) <= historyOldestRow
            {
                return row
            }
            let row = Self.row(for: record, grid: grid)
            historyRows[record.id] = isHistorical ? (record, row) : nil
            return row
        }
        historyOldestRow = oldestRow
        snapshotStamp = stamp
        if recordsChanged {
            cachedRecords = records
            let ids = Set(records.map(\.id))
            historyRows = historyRows.filter { ids.contains($0.key) }
            let hosts = Set(records.compactMap(\.host)).sorted()
            if hosts != knownHosts { knownHosts = hosts }
        }
        if rows != cachedRows { cachedRows = rows }
    }

    var projectLookupPaths: [String] {
        guard projectOnly else { return [] }
        return Set(
            cachedRecords.compactMap(\.workingDirectory)
                + [currentDirectory].compactMap { $0 }
        ).sorted()
    }

    /// Runs once per distinct set of directories; cancellation prevents stale publication.
    func resolveProjectRoots() async {
        let paths = projectLookupPaths
        let roots = await Self.lookupProjectRoots(paths, resolve: projectRoot)
        guard !Task.isCancelled, paths == projectLookupPaths else { return }
        projectRoots = roots
    }

    @concurrent
    private static func lookupProjectRoots(
        _ paths: [String], resolve: @Sendable (String) -> String?
    ) async -> [String: String] {
        var roots: [String: String] = [:]
        for path in paths {
            guard !Task.isCancelled else { break }
            roots[path] = resolve(path)
        }
        return roots
    }

    var rows: [Row] {
        let root = currentDirectory.flatMap { projectRoots[$0] }
        let selected = zip(cachedRecords, cachedRows).compactMap { record, row -> Row? in
            if directoryOnly, let currentDirectory,
                record.workingDirectory != currentDirectory
            {
                return nil
            }
            switch hostScope {
            case .any: break
            case .local: if record.host != nil { return nil }
            case .host(let name): if record.host != name { return nil }
            }
            if projectOnly, let root,
                record.workingDirectory.flatMap({ projectRoots[$0] }) != root
            {
                return nil
            }
            switch exitFilter {
            case .any: break
            case .succeeded: if record.exitStatus != 0 { return nil }
            case .failed: if !record.didFail { return nil }
            }
            return row
        }
        return Self.filter(selected, query: query)
    }

    /// The text filter, as a pure function so it is testable on rows built
    /// by hand.
    nonisolated static func filter(_ rows: [Row], query: String) -> [Row] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return rows }
        return rows.filter { row in
            row.commandText?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
                != nil
        }
    }

}

extension CommandHistoryModel {
    private static func row(for record: CommandRecord, grid: Grid) -> Row {
        let symbolName: String
        let statusDescription: String
        if record.isRunning {
            symbolName = "ellipsis.circle"
            statusDescription = L10n.text("commandHistory.statusRunning")
        } else if record.exitStatus == nil {
            symbolName = "questionmark.circle"
            statusDescription = L10n.text("failure.unknownExit")
        } else if record.exitStatus == 130 {
            symbolName = "minus.circle"
            statusDescription = L10n.text("commandHistory.statusInterrupted")
        } else if record.didFail {
            symbolName = "xmark.circle.fill"
            statusDescription = L10n.format("commandHistory.statusFailed", record.exitStatus ?? 1)
        } else {
            symbolName = "checkmark.circle.fill"
            statusDescription = L10n.text("commandHistory.statusSucceeded")
        }
        // A remote command's column shows its host, not its
        // `workingDirectory`: on a record with a host that field is the
        // *local* directory the pane was in before going remote
        // (`CommandRecord.host`'s doc), which would label the command with
        // a place it never ran in.
        let directoryText: String
        let directoryTooltip: String?
        if let host = record.host {
            directoryText = PaneRemoteState.badge(host)
            directoryTooltip = nil
        } else {
            directoryText =
                record.workingDirectory.map { ($0 as NSString).lastPathComponent }
                ?? L10n.text("commandHistory.unknownDirectory")
            directoryTooltip = record.workingDirectory
        }
        let timestamp = timestampFormatter.string(from: record.startedAt)
        let commandText = PaneShellIntegration.commandLineText(grid: grid, record: record)
        return Row(
            id: record.id, statusSymbolName: symbolName, statusDescription: statusDescription,
            timestamp: timestamp, directoryText: directoryText,
            directoryTooltip: directoryTooltip, commandText: commandText,
            canFillOrRun: commandText != nil,
            accessibilityLabel: L10n.format(
                "commandHistory.a11yRow", statusDescription, timestamp, directoryText,
                commandText ?? L10n.text("commandHistory.textGone")))
    }

    func resetFilters() {
        directoryOnly = false
        projectOnly = false
        exitFilter = .any
        hostScope = .any
        query = ""
    }

    func clearScopeFilters() {
        directoryOnly = false
        projectOnly = false
        exitFilter = .any
        hostScope = .any
    }

    var hasActiveScopeFilters: Bool {
        directoryOnly || projectOnly || exitFilter != .any || hostScope != .any
    }

    var hasMatchesOutsideScopeFilters: Bool {
        guard rows.isEmpty, hasActiveScopeFilters else { return false }
        return !Self.filter(cachedRows, query: query).isEmpty
    }

    var unsearchableRecordCount: Int {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return 0 }
        let root = currentDirectory.flatMap { projectRoots[$0] }
        return zip(cachedRecords, cachedRows).reduce(0) { count, pair in
            let (record, row) = pair
            guard row.commandText == nil else { return count }
            if directoryOnly, let currentDirectory, record.workingDirectory != currentDirectory { return count }
            switch hostScope {
            case .any: break
            case .local: if record.host != nil { return count }
            case .host(let name): if record.host != name { return count }
            }
            if projectOnly, let root, record.workingDirectory.flatMap({ projectRoots[$0] }) != root { return count }
            switch exitFilter {
            case .any: break
            case .succeeded: if record.exitStatus != 0 { return count }
            case .failed: if !record.didFail { return count }
            }
            return count + 1
        }
    }

    func clearHistory() {
        pane?.session?.clearCommandRecords()
        refresh()
    }

    func find(id: Int) {
        guard let pane, pane.shell.focusCommand(id: id) else { return }
        onDismiss?()
        // Its tab first (D30): the keyboard must not go to a hidden pane.
        if let tab = pane.splitController?.tab { tab.controller?.selectTab(tab) }
        pane.view.window?.makeKeyAndOrderFront(nil)
        pane.view.window?.makeFirstResponder(pane.terminalView)
    }

    func fill(id: Int) {
        guard let pane, let record = record(id: id), let text = pane.shell.commandLineText(for: record)
        else {
            refresh()
            lastNotice = L10n.text("toast.cannotFillPrompt")
            pane?.terminalView?.showToast(lastNotice!, kind: .warning)
            return
        }
        guard pane.shell.fillPrompt(with: text) else {
            lastNotice = L10n.text("toast.cannotFillPrompt")
            pane.terminalView?.showToast(lastNotice!, kind: .warning)
            return
        }
        lastNotice = nil
        onDismiss?()
    }

    /// - Parameter id: the command record selected by the user.
    /// - Parameter shown: the text the row drew. The grid is read again
    ///   here, and output can have rewritten the record's row since the
    ///   list last refreshed.
    struct RunActions {
        let readCommand: (Int) -> String?
        let fill: (String) -> Bool
        let fillAndRun: (String) -> Bool
        let showToast: (String) -> Void
    }

    @discardableResult
    func run(id: Int, shown: String?) -> RunOutcome {
        guard let pane else {
            lastNotice = L10n.text("toast.cannotFillPrompt")
            return .unavailable
        }
        return performRun(
            id: id,
            shown: shown,
            actions: RunActions(
                readCommand: { [weak self, weak pane] targetID in
                    guard let self, let pane, let record = self.record(id: targetID) else { return nil }
                    return pane.shell.commandLineText(for: record)
                },
                fill: { [weak pane] text in pane?.shell.fillPrompt(with: text) ?? false },
                fillAndRun: { [weak pane] text in pane?.shell.fillAndRunPrompt(with: text) ?? false },
                showToast: { [weak pane] message in
                    pane?.terminalView?.showToast(message, kind: .warning)
                }))
    }

    @discardableResult
    func performRun(id: Int, shown: String?, actions: RunActions) -> RunOutcome {
        guard let text = actions.readCommand(id) else {
            refresh()
            let message = L10n.text("toast.cannotFillPrompt")
            lastNotice = message
            actions.showToast(message)
            return .unavailable
        }
        // The row shows one line, truncated, and a record is OSC 133 marks
        // that any output can forge: what was never on show is filled, read
        // at the prompt, and run by the user's Return.
        let shouldRun = Self.runs(text, shown: shown, shownWidth: shownCommandWidths[id])
        let written = shouldRun ? actions.fillAndRun(text) : actions.fill(text)
        guard written else {
            let message = L10n.text("toast.cannotFillPrompt")
            lastNotice = message
            actions.showToast(message)
            return .failed
        }
        if shouldRun {
            lastNotice = nil
            onDismiss?()
            return .ran
        }
        let message = L10n.text("toast.historyFilledNotRun")
        lastNotice = message
        actions.showToast(message)
        onDismiss?()
        return .filledForReview
    }

    /// Whether Run may send Return after `text`: the row drew this very
    /// text, and all of it.
    nonisolated static func runs(_ text: String, shown: String?, shownWidth: CGFloat?) -> Bool {
        // A shell can distinguish different byte spellings of the same Unicode path.
        guard let shown, text.utf8.elementsEqual(shown.utf8) else { return false }
        return runsAsShown(text, shownWidth: shownWidth)
    }

    /// One line that fit where the row drew it. Wider, the row's tail
    /// truncation hid the end — `make test` padded out to a payload — so it
    /// is filled instead. Measured, not counted: a wide character takes two
    /// columns, and the column is as wide as the window leaves it. No width
    /// reported yet is not shown. Control, line-separator and concealing
    /// scalars (including tabs, CR/LF, ANSI escapes, bidi overrides and
    /// zero-width characters) cannot be verified as displayed.
    nonisolated static func runsAsShown(_ text: String, shownWidth: CGFloat?) -> Bool {
        guard let shownWidth, shownWidth.isFinite, shownWidth > 0, !text.isEmpty,
            !text.unicodeScalars.contains(where: { scalar in
                let value = scalar.value
                return value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value)
                    || value == 0x2028 || value == 0x2029 || ConcealingScalars.contains(value)
            })
        else { return false }
        let width = commandWidth(text)
        return width > 0 && width <= shownWidth
    }

    /// The row's command text width, as `commandFont` lays it out.
    nonisolated static func commandWidth(_ text: String) -> CGFloat {
        // Keep the font on the line itself. NSStringDrawing can raise an
        // exception while copying attributes for a fallback glyph (U+3000).
        // The typographic advance includes spaces at the end of the row.
        guard !text.isEmpty, let content = CFAttributedStringCreateMutable(nil, 0) else { return 0 }
        CFAttributedStringReplaceString(content, CFRange(location: 0, length: 0), text as CFString)
        let range = CFRange(location: 0, length: CFAttributedStringGetLength(content))
        CFAttributedStringSetAttribute(content, range, kCTFontAttributeName, commandFont())
        let line = CTLineCreateWithAttributedString(content)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The command column's font, one for drawing and measuring.
    nonisolated static func commandFont() -> NSFont {
        .monospacedSystemFont(ofSize: 12, weight: .regular)
    }

    /// The row's command text, as laid out; see `shownCommandWidths`.
    func noteShownCommandWidth(_ width: CGFloat, id: Int) {
        shownCommandWidths[id] = width
    }

    private func record(id: Int) -> CommandRecord? {
        pane?.session?.commandRecords.records.first { $0.id == id }
    }
}
