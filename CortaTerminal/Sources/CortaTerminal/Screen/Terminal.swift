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

/// A terminal: bytes in, grid out — the unit a golden test feeds and a
/// viewport renders (`DECISIONS.md` D07). Not isolated: `TerminalSession`
/// owns the child process and synchronizes access.
public struct Terminal: Sendable {
    private var parser = Parser()
    private var performer: Performer

    /// Bumped by everything here that can change `grid`, and not by what only
    /// reads it or drains an edge from beside it (`takeBell`): a resize built
    /// from a copy of the grid is the current one only if this has not moved
    /// (`TerminalSession.resize`). A method added below that touches
    /// `performer.grid` bumps it too.
    private(set) var gridGeneration: UInt64 = 0

    var imageAllowanceProvider: (@Sendable () -> Int)? {
        get { performer.imageAllowanceProvider }
        set { performer.imageAllowanceProvider = newValue }
    }

    /// See `DirectoryCompletion`. Set before the shell's first prompt.
    public var directoryCompletionToken: String? {
        get { performer.directoryCompletionToken.map { String(decoding: $0, as: UTF8.self) } }
        set { performer.directoryCompletionToken = newValue.map { Array($0.utf8) } }
    }

    public init(
        rows: Int = 24,
        columns: Int = 80,
        scrollbackLimit: Int = Scrollback.defaultLimit,
        commandHistoryLimit: Int = CommandRecordStore.defaultCapacity
    ) {
        self.performer = Performer(
            grid: Grid(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
        )
        self.performer.state.commandRecords = CommandRecordStore(capacity: commandHistoryLimit)
    }

    /// Standalone-core maintenance. Sessions schedule this work off their
    /// state lock; callers holding their own terminal choose an idle point.
    public mutating func compressColdScrollback() {
        gridGeneration &+= 1
        while let work = performer.grid.nextCompressionWork() { performer.grid.installCompression(work.compress()) }
    }

    var hasCompressionWork: Bool { performer.grid.hasCompressionWork }
    func nextCompressionWork() -> Scrollback.CompressionWork? {
        performer.grid.nextCompressionWork()
    }
    mutating func installCompression(_ result: Scrollback.CompressionResult) {
        gridGeneration &+= 1
        performer.grid.installCompression(result)
    }

    /// Independent of `reset()`, as clearing directory history is of clearing
    /// the scrollback.
    public mutating func clearCommandRecords() {
        performer.state.commandRecords.clear()
    }

    /// A grid resized through this setter (`terminal.grid.resize(…)`) has its
    /// reflow's row remaps applied on the way in, as `resize(rows:columns:)`
    /// does: records must never wait in the old coordinates while marks
    /// arrive in the new.
    public var grid: Grid {
        // Swift 6.4.2 can eliminate a snapshot copy across later mutations
        // of this terminal when the getter is inlined. Keep the value return
        // out of line so the grid's copy-on-write storage stays independent.
        @inline(never) get { performer.grid }
        set {
            gridGeneration &+= 1
            performer.grid = newValue
            performer.applyRowRemaps()
        }
    }

    /// Clear Screen keeps a ready shell editor visible without sending input
    /// to the child. A full-screen program owns its canvas; leave it alone.
    public mutating func clearScreen() {
        gridGeneration &+= 1
        guard !performer.grid.isAlternateScreenActive else { return }
        if let promptRow = inputPromptRow {
            let firstRow = promptRow - performer.grid.absoluteRow(ofScreenRow: 0)
            // An editor taller than the screen still owns rows in history.
            // Do not erase its visible tail or invent a partial prompt.
            guard firstRow >= 0, firstRow <= performer.grid.cursor.row else { return }
            performer.grid.clearScreen(keepingRowsFrom: firstRow)
            performer.screenClearedByUser()
        } else {
            performer.grid.clearScreen()
        }
    }

    /// `RIS`, applied here rather than written to the child's input, which
    /// carries only what the user typed (`SECURITY.md` §6).
    public mutating func reset() {
        feed(Array("\u{1B}c".utf8))
    }

    /// A chunk may end mid-character or mid-sequence; all decoding state
    /// lives in the terminal.
    public mutating func feed(_ bytes: some Sequence<UInt8>) {
        gridGeneration &+= 1
        parser.parse(bytes, performer: &performer)
    }

    /// Contiguous, so `Parser` can batch printable ASCII.
    public mutating func feed(_ bytes: [UInt8]) {
        gridGeneration &+= 1
        parser.parse(bytes, performer: &performer)
    }

    /// Contiguous, and fed without a copy: the reader's lock slices.
    public mutating func feed(_ bytes: ArraySlice<UInt8>) {
        gridGeneration &+= 1
        parser.parse(bytes, performer: &performer)
    }

    /// As `feed(_: ArraySlice)`, but a large image transmission is not
    /// decoded in the parse: the feed stops right after it and returns how
    /// many bytes it consumed. The caller takes the transmission
    /// (`takeDeferredImage`), decodes it without holding whatever guards
    /// this terminal, completes it, and feeds the rest.
    var verifiesCommandDirectories: Bool {
        get { performer.verifiesCommandDirectories }
        set { performer.verifiesCommandDirectories = newValue }
    }

    mutating func takePendingCommandDirectory() -> (recordID: Int, path: String)? {
        defer { performer.pendingCommandDirectory = nil }
        return performer.pendingCommandDirectory
    }

    mutating func confirmCommandDirectory(_ directory: String, for recordID: Int) {
        performer.state.commandRecords.confirmDirectory(directory, for: recordID)
    }

    mutating func feedDeferringImageDecode(_ bytes: ArraySlice<UInt8>) -> Int {
        gridGeneration &+= 1
        performer.defersLargeImageDecoding = true
        performer.defersAlternateScreenReflow = true
        defer {
            performer.defersLargeImageDecoding = false
            performer.defersAlternateScreenReflow = false
            performer.endsDisplaySlice = false
        }
        return parser.parse(bytes, performer: &performer, stoppingAfterAPC: true)
    }

    var hasDeferredAlternateScreenExit: Bool { performer.state.deferredAlternateScreenExit }

    mutating func completeDeferredAlternateScreenExit(_ prepared: Grid) {
        gridGeneration &+= 1
        performer.completeAlternateScreenExit(prepared: prepared)
    }

    mutating func takeDeferredImage() -> DeferredImageTransmission? {
        guard let deferred = performer.state.deferredImage else { return nil }
        performer.state.deferredImage = nil
        performer.state.decodingImageBytes = deferred.peakByteEstimate
        return deferred
    }

    /// Stores and places a deferred transmission, and queues its reply, as
    /// an inline decode would have at the point the feed stopped.
    mutating func completeDeferredImage(_ decoded: DecodedImageTransmission) {
        gridGeneration &+= 1
        performer.completeDeferredImage(decoded)
    }

}

// MARK: - Size, modes and what is drained per frame

extension Terminal {
    /// `Grid.resize`, keeping command records on their rows through a reflow.
    /// Resize through this, not `grid`, or the records point where the rows
    /// used to be.
    public mutating func resize(rows: Int, columns: Int) {
        gridGeneration &+= 1
        performer.grid.resize(rows: rows, columns: columns)
        performer.applyRowRemaps()
    }

    mutating func clearHistory() {
        gridGeneration &+= 1
        performer.grid.clearAllHistory()
    }

    var hasPendingOutput: Bool { !performer.state.outputBuffer.isEmpty }

    public var isBracketedPasteEnabled: Bool { performer.state.bracketedPasteEnabled }

    public var mouseTrackingMode: MouseTrackingMode { performer.state.mouseTrackingMode }

    public var isSgrMouseEncodingEnabled: Bool { performer.state.sgrMouseEncodingEnabled }

    public var isSynchronizedOutputEnabled: Bool { performer.state.synchronizedOutputEnabled }

    public var synchronizedOutputEpisode: Int { performer.state.synchronizedOutputEpisode }

    /// Ends `?2026` without the child's DECRST: a crashed or buggy child never
    /// sends it, and gating presents on it would freeze the pane.
    public mutating func endSynchronizedOutput() {
        performer.state.synchronizedOutputEnabled = false
    }

    public var isFocusReportingEnabled: Bool { performer.state.focusReportingEnabled }

    /// The wheel should send arrow keys (`?1007`): on the alternate screen,
    /// alternate scroll on, mouse reporting off.
    public var wheelSendsArrowKeys: Bool {
        performer.grid.isAlternateScreenActive && performer.state.alternateScrollEnabled
            && performer.state.mouseTrackingMode == .off
    }

    public var isNewLineModeEnabled: Bool { performer.state.newLineModeEnabled }

    public var applicationCursorKeysEnabled: Bool {
        performer.state.applicationCursorKeysEnabled
    }

    public var applicationKeypadEnabled: Bool {
        performer.state.applicationKeypadEnabled
    }

    /// Seeded by the app from its palette, so a query answers with what is
    /// drawn; read back to render what the child set.
    public var dynamicColors: DynamicColors {
        get { performer.state.dynamicColors }
        set {
            performer.state.dynamicColors = newValue
            performer.state.dynamicColorDefaults = newValue
            performer.state.dynamicColorOverrides.removeAll()
        }
    }

    /// Updates theme resources atomically with respect to the parser. OSC overrides survive.
    /// Returns a fixed report only for an actual dark/light transition with ?2031 set.
    public mutating func updateTheme(colors: DynamicColors, isDark: Bool) -> [UInt8] {
        let changed = performer.state.isDark != isDark
        performer.state.isDark = isDark
        performer.state.dynamicColorDefaults = colors
        if !performer.state.dynamicColorOverrides.contains(10) {
            performer.state.dynamicColors.foreground = colors.foreground
        }
        if !performer.state.dynamicColorOverrides.contains(11) {
            performer.state.dynamicColors.background = colors.background
        }
        if !performer.state.dynamicColorOverrides.contains(12) { performer.state.dynamicColors.cursor = colors.cursor }
        performer.state.dynamicColors.selection = colors.selection
        if changed, performer.state.colorSchemeReportingEnabled {
            return Array("\u{1B}[?997;\(isDark ? 1 : 2)n".utf8)
        }
        return []
    }

    public var selectionBackground: Color { performer.state.selectionBackground }
    public var selectionForeground: Color { performer.state.selectionForeground }

    public var indexedPalette: IndexedPalette {
        get { performer.state.indexedPalette }
        set { performer.state.indexedPalette = newValue }
    }

    public var specialColors: SpecialColors {
        get { performer.state.specialColors }
        set { performer.state.specialColors = newValue }
    }

    public var keyboardEnhancements: KeyboardEnhancementFlags {
        performer.state.keyboardProtocol.current
    }

    // The `take…` accessors drain: each event is reported once, not on every
    // frame after it.

    public mutating func takeBell() -> Bool {
        let requested = performer.state.bellRequested
        performer.state.bellRequested = false
        return requested
    }

    public var pointerShape: String? {
        performer.grid.isAlternateScreenActive
            ? performer.state.pointerAlternate.current : performer.state.pointerMain.current
    }
    public mutating func takeProgramAttention() -> ProgramAttention? {
        defer { performer.state.attention = nil }
        return performer.state.attention
    }
    public var programStatuses: [String: ProgramStatus] { performer.state.programSignals.statuses }
    public var programBlockedEpisode: Int { performer.state.programSignals.blockedEpisode }
    var programBlockedEdges: Int { performer.state.programSignals.blockedEdges }
    /// The session's stamp on the waits a slice began (`ProgramStatus.reporter`).
    mutating func stampProgramWaits(_ program: ForegroundProgram?) {
        performer.state.programSignals.stampWaits(program)
    }
    public var programTabMetadata: ProgramStatus? { performer.state.programSignals.tabMetadata }
    public var programProgress: ProgramProgress? { performer.state.programSignals.progress }
    public mutating func takeDesktopNotification() -> DesktopNotification? {
        defer { performer.state.programSignals.notification = nil }
        return performer.state.programSignals.notification
    }
    /// kitty close requests since the last read, oldest first.
    public mutating func takeClosedNotificationIDs() -> [String] {
        defer { performer.state.programSignals.closedIDs.removeAll() }
        return performer.state.programSignals.closedIDs
    }
    /// Outer optional: an edge occurred. Inner optional: no specific kind.
    public mutating func takeBlockedStatus() -> ProgramStatus.Kind?? {
        defer {
            performer.state.programSignals.blocked = nil
            performer.state.programSignals.blockedID = nil
        }
        return performer.state.programSignals.blocked
    }

    /// Everything a pane's agent state reads after output, drained in one
    /// pass so the app takes the session lock once per signal, not ten times.
    public mutating func takeProgramSignals() -> ProgramSignalSnapshot {
        ProgramSignalSnapshot(
            statuses: programStatuses, blockedEpisode: programBlockedEpisode,
            tabMetadata: programTabMetadata, progress: programProgress,
            blocked: takeBlockedStatus(), closedNotificationIDs: takeClosedNotificationIDs(),
            notification: takeDesktopNotification(),
            attention: takeProgramAttention(), pointerShape: pointerShape,
            hasShellIntegration: hasShellIntegration, isCommandRunning: isCommandRunning,
            lastExitStatus: commandRecords.lastCompleted?.exitStatus)
    }

    public var windowTitle: String? { performer.state.windowTitle }
    public var directoryCompletion: DirectoryCompletion? { performer.state.directoryCompletion }
    public var historySuggestion: HistorySuggestion? { performer.state.historySuggestion }

    /// Local-or-nil by construction, so always safe for a local spawn.
    public var workingDirectory: String? { performer.state.workingDirectory }

    /// Informational only; nothing that spawns a process may read it.
    public var remoteContext: RemoteContext? { performer.state.remoteContext }

    /// `false` without shell integration too, which is why the app keeps its
    /// keystroke heuristic as a fallback.
    public var isCommandRunning: Bool { performer.state.isCommandRunning }

    /// Whether the shell has ever emitted an OSC 133 mark.
    public var hasShellIntegration: Bool { performer.state.promptRow != nil }

    /// `nil` unless `B` landed on the same row as this prompt's `A`.
    public var promptEndPosition: (row: Int, column: Int)? {
        guard let row = performer.state.promptRow, let column = performer.state.promptEndColumn
        else { return nil }
        return (row, column)
    }

    /// A ready prompt, including multi-line prompts; nil while printing a
    /// prompt or between command completion and the next prompt's B mark.
    public var inputPromptRow: Int? {
        guard performer.state.sawPromptEnd, !performer.state.isCommandRunning,
            performer.state.commandExitStatus == nil else { return nil }
        return performer.state.promptRow
    }

    public var commandRecords: CommandRecordStore { performer.state.commandRecords }

    public mutating func takeFinishedCommand() -> Int? {
        let status = performer.state.finishedCommandExitStatus
        performer.state.finishedCommandExitStatus = nil
        return status
    }

    /// OSC 52 writes; the app decides whether to honour them.
    public mutating func takeClipboardCopy() -> String? {
        takeClipboardCopyRequest()?.text
    }

    /// The oldest write not yet taken, with its own status replies; call
    /// until nil to drain them in order.
    public mutating func takeClipboardCopyRequest() -> ClipboardCopyRequest? {
        guard !performer.state.pendingClipboardCopies.isEmpty else { return nil }
        let pending = performer.state.pendingClipboardCopies.removeFirst()
        func status(_ word: String) -> [UInt8] {
            pending.acknowledged ? Array("\u{1B}]5522;type=write:status=\(word)\u{1B}\\".utf8) : []
        }
        return ClipboardCopyRequest(
            text: pending.text, acknowledgement: status("DONE"), refusal: status("EPERM"), failure: status("EIO"))
    }

    /// Image bytes this terminal may hold in all, set from an
    /// `ImageMemoryBudget` before each feed; `Int.max` leaves only the pane cap.
    public var imageByteAllowance: Int {
        get { performer.state.imageByteAllowance }
        set { performer.state.imageByteAllowance = newValue }
    }

    /// Image bytes held on both screens, plus an unfinished transmission at
    /// its decoded size — what this terminal charges an `ImageMemoryBudget`.
    public var retainedImageBytes: Int {
        performer.grid.retainedImageBytes
            + (performer.state.pendingImageTransmission?.base64.count ?? 0) / 4 * 3
            + (performer.state.itermImage?.base64.count ?? 0) / 4 * 3
            + (performer.state.deferredImage?.peakByteEstimate ?? 0)
            + performer.state.decodingImageBytes
    }

    /// Query responses; `TerminalSession` writes them to the PTY after every
    /// `feed`.
    public mutating func takeOutput() -> [UInt8] {
        let output = performer.state.outputBuffer
        performer.state.outputBuffer = []
        return output
    }

    public func dump(options: DumpOptions = .default) -> String {
        performer.grid.dump(options: options)
    }
}
