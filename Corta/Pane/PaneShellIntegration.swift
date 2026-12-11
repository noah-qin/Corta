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

/// What shell integration needs from the pane.
protocol PaneShellIntegrationHost: AnyObject {
    var session: TerminalSession! { get }
    var isOperable: Bool { get }
    var terminalView: TerminalView! { get }
    var terminalRenderer: TerminalRenderer! { get }
    var isFocusedPane: Bool { get }
    var topInset: CGFloat { get }
    var fontSize: CGFloat { get }
    var fontStyle: FontStyle { get }
    /// Rows above the live bottom; a jump scrolls it.
    var scrollOffset: Int { get set }
    var search: PaneSearch { get }
    var pointer: PanePointer { get }
    var commands: PaneCommands { get }
    func invalidateDisplay()
}

/// What OSC 133 marks make possible: command jumps (the viewport moves in
/// document rows), the commands copy, snapshot, export and open-reference
/// act on, history fill and run, the status marks beside each prompt and
/// directory completion at it — plus the OSC 52 clipboard drain, which
/// arrives through the same output path.
final class PaneShellIntegration: NSObject, NSMenuItemValidation {
    weak var host: PaneShellIntegrationHost?

    /// Cleared when the viewport moves (the pane's `scrollOffset` `didSet`),
    /// so `effectiveCommand` never targets a command scrolled out of view.
    /// `jumpToCommand` sets it after its own scroll.
    var selectedCommandID: Int?
    weak var statusSession: TerminalSession?
    var statusRevision: UInt64 = 0
    var statusByRow: [Int: Int] = [:]
    /// The command store's `statusRevision` and running flag as the last
    /// output batch found them (`noteCommandState`): they change only with
    /// output, so a frame need not lock the session to read them again.
    private(set) var knownStatusRevision: UInt64 = 0
    private(set) var knownCommandRunning = false
    /// What the status tooltips were last built from; the same key builds
    /// the same rows, so a frame that changes none of it builds none.
    var statusOverlayKey: Int?

    /// From the output batch's one read of the session's command state.
    func noteCommandState(statusRevision: UInt64, isCommandRunning: Bool) {
        knownStatusRevision = statusRevision
        knownCommandRunning = isCommandRunning
    }

    /// The last background scan of `openFileReferenceInCommand`. Menu
    /// validation reads this and never walks the output itself.
    private var commandReferenceProbe: CommandReferenceProbe?
    /// The command whose scan is already running, so opening the menu does
    /// not queue another walk of the same output.
    private var commandReferenceProbeInFlight: CommandReferenceProbe.Key?
    private var commandReferenceProbeToken: UInt64 = 0

    init(host: PaneShellIntegrationHost? = nil) {
        self.host = host
    }

    // The pane's state, read and written where the code that uses it reads
    // it best.
    var session: TerminalSession! { host?.session ?? nil }
    private var isOperable: Bool { host?.isOperable ?? false }
    var terminalView: TerminalView? { host?.terminalView ?? nil }
    var terminalRenderer: TerminalRenderer? { host?.terminalRenderer ?? nil }
    var isFocusedPane: Bool { host?.isFocusedPane ?? false }
    var topInset: CGFloat { host?.topInset ?? 0 }
    var scrollOffset: Int {
        get { host?.scrollOffset ?? 0 }
        set { host?.scrollOffset = newValue }
    }
    private func invalidateDisplay() { host?.invalidateDisplay() }

    // MARK: - Command to command

    @objc func jumpToPreviousCommand(_: Any?) { jumpToCommand(backwards: true) }
    @objc func jumpToNextCommand(_: Any?) { jumpToCommand(backwards: false) }

    /// Scrolls the nearest prompt in that direction to the top and makes it
    /// `effectiveCommand`. Walks `CommandRecordStore.records` by absolute row
    /// (`Grid.absoluteRow`), so scrollback and screen need no special case.
    private func jumpToCommand(backwards: Bool, failedOnly: Bool = false) {
        guard session != nil else { return }
        let grid = session.snapshot()
        let records = session.commandRecords.records.filter { !failedOnly || $0.didFail }
        // A mark with no command behind it — OSC 1337 SetMark — is a stop too.
        let marks = failedOnly ? [] : grid.promptRows
        guard !records.isEmpty || !marks.isEmpty else {
            // No marks: no shell integration, so don't jump anywhere.
            NSSound.beep()
            return
        }
        let viewportTop = ScrollbackCoordinates.viewportTopRow(
            totalPushed: grid.scrollback.totalPushed, scrollOffset: scrollOffset)
        let rows = Set(records.map(\.promptRow)).union(marks).sorted()
        let target = backwards ? rows.last { $0 < viewportTop } : rows.first { $0 > viewportTop }
        guard let target else { return }
        if let record = records.last(where: { $0.promptRow == target }) {
            land(on: record, in: grid)
        } else {
            scroll(toRow: target, in: grid)
            selectedCommandID = nil
            invalidateDisplay()
        }
    }

    /// Scrolls `record`'s prompt to the top and selects it; shared with
    /// `focusCommand(id:)` so the two can't disagree.
    private func land(on record: CommandRecord, in grid: Grid) {
        scroll(toRow: record.promptRow, in: grid)
        selectedCommandID = record.id
        invalidateDisplay()
    }

    private func scroll(toRow row: Int, in grid: Grid) {
        scrollOffset = min(
            max(0, ScrollbackCoordinates.offset(forRow: row, totalPushed: grid.scrollback.totalPushed)),
            grid.scrollback.count)
    }

    /// Lands on a command from a notification click (`TaskNotifier` tags it
    /// with the id). False if the bounded store has since dropped it.
    @discardableResult
    func focusCommand(id: Int) -> Bool {
        guard isOperable,
            let record = session.commandRecords.records.first(where: { $0.id == id })
        else { return false }
        land(on: record, in: session.snapshot())
        return true
    }

    // MARK: - Failed commands

    @objc func jumpToPreviousFailedCommand(_: Any?) {
        jumpToCommand(backwards: true, failedOnly: true)
    }

    @objc func jumpToNextFailedCommand(_: Any?) {
        jumpToCommand(backwards: false, failedOnly: true)
    }

    /// Greys the failed-command items when nothing failed.
    var hasFailedCommands: Bool {
        guard session != nil else { return false }
        return session.commandRecords.records.contains { $0.didFail }
    }

    // MARK: - The last command's output

    /// Copies `effectiveCommand`'s output, bounded by its marks, instead of a
    /// drag-while-scrolling selection. A toast reports either outcome.
    @objc func copyLastCommandOutput(_: Any?) {
        copyCommandOutput(for: effectiveCommand)
    }

    func copyCommandOutput(for record: CommandRecord?, pasteboard: NSPasteboard = .general) {
        guard isOperable else { return }
        guard let text = commandOutputText(for: record), !text.isEmpty else {
            // No marks means no integration; no completed command means a fresh
            // prompt. Say so either way.
            terminalView?.showToast(
                L10n.text(
                    hasShellIntegration ? "toast.noCommandOutput" : "toast.noShellIntegration"),
                kind: .warning)
            return
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        terminalView?.showToast(L10n.text("toast.copiedCommandOutput"))
    }

    @objc func searchCommandHistory(_: Any?) {
        guard isOperable, let pane = host as? TerminalPaneViewController else { return }
        CommandHistoryController.shared.show(for: pane)
    }

    /// A completed command's output as text.
    /// Nil for a failed pane, whose menu still validates this.
    func commandOutputText(for record: CommandRecord?) -> String? {
        guard isOperable else { return nil }
        return Self.commandOutputText(grid: session.snapshot(), record: record)
    }

    /// Pure, for `CommandOutputTests`. Without a `C` mark it starts one row
    /// past the prompt, which is a row too many for a two-line prompt.
    nonisolated static func commandOutputText(grid: Grid, record: CommandRecord?) -> String? {
        guard let range = commandOutputRange(grid: grid, record: record) else { return nil }
        let text = Selection.text(of: range, in: grid)
        return text.isEmpty ? nil : text
    }

    /// Whether `commandOutputText` would have text, without building it.
    /// Menu validation runs on every menu open and key equivalent, and
    /// building a long command's whole output there to test it for
    /// emptiness was a stall. `Selection.text` joins rows with newlines, so
    /// only a one-row range can come out empty: then the row is read.
    nonisolated static func hasCommandOutput(grid: Grid, record: CommandRecord?) -> Bool {
        guard let range = commandOutputRange(grid: grid, record: record) else { return false }
        guard range.start.row == range.end.row else { return true }
        return grid.documentLine(range.start.row).cells.contains { $0.scalar > 0x20 }
    }

    /// The document range of a completed command's output; nil while running
    /// or empty. `exportCommandOutput(_:)` needs the range itself.
    nonisolated static func commandOutputRange(grid: Grid, record: CommandRecord?) -> SelectionRange? {
        guard let record, let end = record.endRow else { return nil }
        let start = record.outputStartRow ?? record.promptRow + 1
        guard start < end else { return nil }
        let base = grid.scrollback.totalPushed
        return SelectionRange(
            anchor: SelectionPoint(
                row: ScrollbackCoordinates.relativeRow(start, totalPushed: base), column: 0),
            head: SelectionPoint(
                row: ScrollbackCoordinates.relativeRow(end - 1, totalPushed: base),
                column: grid.columns - 1))
    }

    // MARK: - Command history: find/fill/run

    /// A historic command's text, read back from the grid (records keep only
    /// rows). Nil without a `B` mark on the prompt row, or once scrolled out;
    /// `CommandHistoryController` then greys Fill and Run.
    func commandLineText(for record: CommandRecord?) -> String? {
        Self.commandLineText(grid: session.snapshot(), record: record)
    }

    nonisolated static func commandLineText(grid: Grid, record: CommandRecord?) -> String? {
        guard let record, let column = record.promptEndColumn else { return nil }
        guard let end = record.outputStartRow ?? record.endRow, end > record.promptRow
        else { return nil }
        let base = grid.scrollback.totalPushed
        guard end - base > grid.documentRowRange.lowerBound,
            let first = grid.documentRowRange.first, record.promptRow - base < grid.rows
        else { return nil }
        let promptRow = record.promptRow - base
        let range = SelectionRange(
            anchor: SelectionPoint(
                row: max(first, promptRow),
                column: promptRow < first ? 0 : column),
            head: SelectionPoint(
                row: min(grid.rows - 1, end - 1 - base),
                column: grid.columns - 1))
        let text = Selection.text(of: range, in: grid).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Writes `text` at the prompt only under `canChangeDirectorySafely`
    /// (integration present, nothing typed). Returns whether it wrote.
    @discardableResult
    func fillPrompt(with text: String) -> Bool {
        writeHistory(text, run: false)
    }

    /// `fillPrompt(with:)` then Return, as if the user typed it.
    @discardableResult
    func fillAndRunPrompt(with text: String) -> Bool {
        writeHistory(text, run: true)
    }

    private func writeHistory(_ text: String, run: Bool) -> Bool {
        let bracketed = host?.commands.bracketedPasteEnabled() ?? false
        guard host?.commands.canChangeDirectorySafely == true,
            Paste.historyBytes(for: text, bracketedPasteEnabled: bracketed) != nil
        else { return false }
        // A paste, so Ctrl-C can drop it like one; the Return rides with the
        // closing marker, so neither backpressure nor a cancel can run a
        // partly inserted command.
        let chunks = Paste.chunks(
            for: Paste.sanitized(text), bracketedPasteEnabled: bracketed, trailer: run ? [0x0D] : [])
        switch session.write(paste: chunks, closing: Paste.closing(bracketedPasteEnabled: bracketed)) {
        case .accepted:
            host?.terminalView?.noteUserInput()
            return true
        case .backpressured, .stopped, .failed: return false
        }
    }

    /// The last completed command at or before the viewport top, pure.
    ///
    /// Filters `!isRunning`: every prompt opens a record at `OSC 133 ; A`, so
    /// when idle at the bottom the nearest record is the fresh empty one, not
    /// the command that just finished.
    nonisolated static func viewportCommand(
        in records: CommandRecordStore, grid: Grid, scrollOffset: Int
    ) -> CommandRecord? {
        let viewportTop = ScrollbackCoordinates.viewportTopRow(
            totalPushed: grid.scrollback.totalPushed, scrollOffset: scrollOffset)
        let bound = scrollOffset > 0 ? viewportTop + grid.rows : Int.max
        return records.records.last { !$0.isRunning && $0.promptRow <= bound }
    }

    /// The viewport command's output, for `CommandOutputTests`.
    nonisolated static func commandOutput(
        in grid: Grid, records: CommandRecordStore, scrollOffset: Int
    ) -> String? {
        commandOutputText(
            grid: grid, record: viewportCommand(in: records, grid: grid, scrollOffset: scrollOffset))
    }

    var hasShellIntegration: Bool {
        session?.hasShellIntegration == true
    }

    // MARK: - Command identity

    /// The target of copy, snapshot, export and open reference: the
    /// jump-selected command (cleared when the viewport scrolls away), else
    /// the viewport rule.
    var effectiveCommand: CommandRecord? {
        guard isOperable else { return nil }
        if let id = selectedCommandID,
            let record = session.commandRecords.records.first(where: { $0.id == id })
        {
            return record
        }
        return viewportCommand ?? latestCompletedCommand
    }

    /// The nearest prompt at or before the viewport top, so actions follow a
    /// scroll up.
    var viewportCommand: CommandRecord? {
        guard isOperable else { return nil }
        return Self.viewportCommand(
            in: session.commandRecords, grid: session.snapshot(), scrollOffset: scrollOffset)
    }

    /// The most recently completed command, regardless of scroll: a menu
    /// "last command" means the one that just finished.
    var latestCompletedCommand: CommandRecord? {
        guard isOperable else { return nil }
        return session.commandRecords.lastCompleted
    }

    /// Snapshots a still-running command's output so far — a build log at
    /// minute three is worth reading.
    @objc func snapshotRunningCommandOutput(_: Any?) {
        guard isOperable else { return }
        let grid = session.snapshot()
        guard let record = session.commandRecords.last, record.isRunning else {
            terminalView?.showToast(L10n.text("toast.noCommandRunning"), kind: .warning)
            return
        }
        let startRow = record.outputStartRow ?? record.promptRow + 1
        let endRow = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        guard startRow < endRow else {
            terminalView?.showToast(L10n.text("toast.noCommandOutput"), kind: .warning)
            return
        }
        let base = grid.scrollback.totalPushed
        let range = SelectionRange(
            anchor: SelectionPoint(
                row: ScrollbackCoordinates.relativeRow(startRow, totalPushed: base), column: 0),
            head: SelectionPoint(
                row: ScrollbackCoordinates.relativeRow(endRow - 1, totalPushed: base),
                column: grid.columns - 1))
        let text = Selection.text(of: range, in: grid)
        guard !text.isEmpty else {
            terminalView?.showToast(L10n.text("toast.noCommandOutput"), kind: .warning)
            return
        }
        let stamped = "\(L10n.format("snapshot.header", Self.snapshotTimestampFormatter.string(from: Date())))\n\(text)"
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(stamped, forType: .string)
        terminalView?.showToast(L10n.text("toast.snapshotCopied"))
    }

    private static let snapshotTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()

}

// MARK: - Menu validation

extension PaneShellIntegration {

    var canScanCommandReference: Bool { isOperable && effectiveCommand != nil }

    /// Opens the last `path:line[:column]` in `effectiveCommand`'s output
    /// with the same logic as ⌘-click (`PanePointer`).
    @objc func openFileReferenceInCommand(_: Any?) {
        guard isOperable, let host, let source = session else { return }
        let record = effectiveCommand
        let grid = source.snapshot()
        let directory = source.workingDirectory
        let remote = (host as? TerminalPaneViewController)?.remote.state
        let scan = Task.detached(priority: .userInitiated) {
            PanePointer.detectedReferenceInCommand(record, grid: grid)
        }
        Task { [weak self, weak source] in
            let reference = await scan.value
            guard let self, let source, self.isOperable, self.session === source,
                self.effectiveCommand == record, source.workingDirectory == directory,
                (self.host as? TerminalPaneViewController)?.remote.state == remote else { return }
            self.host?.pointer.openDetected(reference) { [weak self] in
                self?.terminalView?.showToast(L10n.text("toast.noFileReferenceInCommand"), kind: .warning)
            }
        }
    }

    /// Greys out items that need shell integration or a terminal, and the
    /// failed-command items without a failure: a disabled item says "not
    /// here" where a beep says nothing.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(jumpToPreviousCommand(_:)), #selector(jumpToNextCommand(_:)):
            return hasShellIntegration
        case #selector(jumpToPreviousFailedCommand(_:)),
            #selector(jumpToNextFailedCommand(_:)):
            return hasShellIntegration && hasFailedCommands
        case #selector(copyLastCommandOutput(_:)):
            guard isOperable else { return false }
            return Self.hasCommandOutput(grid: session.snapshot(), record: effectiveCommand)
        case #selector(snapshotRunningCommandOutput(_:)):
            guard isOperable else { return false }
            return session.commandRecords.last?.isRunning == true
        case #selector(openFileReferenceInCommand(_:)):
            return openFileReferenceItemEnabled()
        case #selector(searchCommandHistory(_:)):
            return isOperable
        default:
            return true
        }
    }

    /// Enabled when a finished scan found a reference that may open, or when
    /// the scan has not answered yet. An empty output range is the only
    /// immediate "no": discovering a reference walks up to 2,000 rows and
    /// stays on the background path the action already uses.
    private func openFileReferenceItemEnabled() -> Bool {
        guard let record = effectiveCommand else { return false }
        let endRow = commandOutputEndRow(record)
        let start = record.outputStartRow ?? record.promptRow + 1
        let lookup = host?.pointer.lookUpReference(commandReferenceProbe?.reference)
        let enabled = Self.commandReferenceItemEnabled(
            isOperable: isOperable, hasHost: host != nil, hasOutput: start < endRow,
            probe: commandReferenceProbe, commandID: record.id, endRow: endRow, lookup: lookup)
        if enabled, commandReferenceProbe?.key != CommandReferenceProbe.Key(commandID: record.id, endRow: endRow) {
            scheduleCommandReferenceProbe(record, endRow: endRow)
        }
        return enabled
    }

    /// `true` while a scan is still running, so the menu does not wait on it.
    /// A finished scan that found nothing, or a path already known not to
    /// open, is `false`.
    static func commandReferenceItemEnabled(
        isOperable: Bool, hasHost: Bool, hasOutput: Bool,
        probe: CommandReferenceProbe?, commandID: Int, endRow: Int,
        lookup: PanePointer.ReferenceLookup?
    ) -> Bool {
        guard isOperable, hasHost, hasOutput else { return false }
        guard let probe, probe.key == CommandReferenceProbe.Key(commandID: commandID, endRow: endRow)
        else { return true }
        if case .resolved(nil) = lookup { return false }
        return probe.reference != nil
    }

    private func commandOutputEndRow(_ record: CommandRecord) -> Int {
        if let endRow = record.endRow { return endRow }
        let grid = session.snapshot()
        return grid.absoluteRow(ofScreenRow: grid.cursor.row)
    }

    /// One scan at a time for a command's current output. A newer end row
    /// replaces it; a stale answer is dropped.
    private func scheduleCommandReferenceProbe(_ record: CommandRecord, endRow: Int) {
        let key = CommandReferenceProbe.Key(commandID: record.id, endRow: endRow)
        guard commandReferenceProbeInFlight != key else { return }
        commandReferenceProbeInFlight = key
        let grid = session.snapshot()
        commandReferenceProbeToken &+= 1
        let token = commandReferenceProbeToken
        let scan = Task.detached(priority: .utility) {
            PanePointer.detectedReferenceInCommand(record, grid: grid)
        }
        Task { [weak self] in
            let reference = await scan.value
            guard let self, self.commandReferenceProbeToken == token else { return }
            self.commandReferenceProbe = CommandReferenceProbe(key: key, reference: reference)
            if self.commandReferenceProbeInFlight == key { self.commandReferenceProbeInFlight = nil }
        }
    }

    // MARK: - OSC 52

    /// Puts OSC 52 text on the pasteboard if the user allows it. Called per
    /// output batch from the damage pass; the policy lives here because the
    /// core has no pasteboard and no user.
    /// Every queued write, oldest first, each answered on its own.
    func drainClipboardRequests() {
        while let request = session.takeClipboardCopyRequest() {
            guard ConfigurationStore.shared.configuration.allowClipboardWrite else {
                if !request.refusal.isEmpty { session.write(request.refusal) }
                continue
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let reply = pasteboard.setString(request.text, forType: .string) ? request.acknowledgement : request.failure
            if !reply.isEmpty { session.write(reply) }
        }
    }

    // MARK: - Status marks and directory completion

    func handleDirectoryCompletionKey(_ event: NSEvent) -> Bool {
        if let terminalView, terminalView.shellOverlay.historySuggestion != nil {
            let overlay = terminalView.shellOverlay
            let eligible = ConfigurationStore.shared.configuration.historySuggestions && isFocusedPane
                && scrollOffset == 0 && host?.search.bar == nil && !session.isCommandRunning
                && !session.isAlternateScreenActive && !terminalView.hasMarkedText()
            let sequence = eligible ? ShellOverlayView.historyKeySequence(for: event) : nil
            overlay.hideCompletion()
            guard let sequence else { return false }
            session.write(Array(sequence.utf8))
            return true
        }
        guard let terminalView, let state = terminalView.shellOverlay.completion,
            !state.candidates.isEmpty else { return false }
        guard ConfigurationStore.shared.configuration.directoryCompletion,
            isFocusedPane, !session.isCommandRunning, !session.isAlternateScreenActive,
            event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
            !terminalView.hasMarkedText() else {
            terminalView.shellOverlay.hideCompletion()
            return false
        }
        switch event.keyCode {
        case 48 where !event.modifierFlags.contains(.shift): // Tab only fills; Shift+Tab stays with the shell.
            acceptDirectoryCompletion(index: state.selectedIndex)
            return true
        case 123, 124:
            // Only horizontal arrows select; up/down retain shell history navigation.
            let next = event.keyCode == 124
            session.write(Array((next ? "\u{1b}[98~" : "\u{1b}[97~").utf8))
            return true
        case 53:
            session.write(Array("\u{1b}[96~".utf8))
            terminalView.shellOverlay.hideCompletion()
            return true
        default:
            terminalView.shellOverlay.hideCompletion()
            return false
        }
    }

    func acceptDirectoryCompletion(index: Int) {
        guard let terminalView, let state = terminalView.shellOverlay.completion,
            state.candidates.indices.contains(index), !session.isCommandRunning,
            isFocusedPane, !session.isAlternateScreenActive else { return }
        // Only fixed widget sequences, never bytes originating from PTY output.
        let delta = index - state.selectedIndex
        let movement = delta < 0 ? "\u{1b}[97~" : "\u{1b}[98~"
        session.write(Array((String(repeating: movement, count: abs(delta)) + "\u{1b}[99~").utf8))
        terminalView.shellOverlay.hideCompletion()
        terminalView.window?.makeFirstResponder(terminalView)
    }
}

/// A command-output scan finished off the main thread. `reference` is nil
/// when the bounded walk found nothing to open.
struct CommandReferenceProbe {
    struct Key: Equatable {
        var commandID: Int
        var endRow: Int
    }

    var key: Key
    var reference: FileReferenceDetection.Reference?
}
