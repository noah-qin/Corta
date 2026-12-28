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

import Darwin
import Foundation
import Synchronization

/// What the terminal reports about itself: modes, colours, titles, directories and command records. Any thread.
extension TerminalSession {
    /// Without a full `snapshot()`; read on every scroll and output batch.
    public var scrollbackTotalPushed: Int {
        registerStateWaiter { state.withLock { $0.terminal.grid.scrollback.totalPushed } }
    }

    public var isBracketedPasteEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.isBracketedPasteEnabled } }
    }

    /// `.off` unless SGR encoding is on; both read under one lock.
    public var sgrMouseTrackingMode: MouseTrackingMode {
        registerStateWaiter {
            state.withLock {
                $0.terminal.isSgrMouseEncodingEnabled ? $0.terminal.mouseTrackingMode : .off
            }
        }
    }

    /// Can go false without the child's DECRST (timeout, exit).
    public var isSynchronizedOutputEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.isSynchronizedOutputEnabled } }
    }

    public var isFocusReportingEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.isFocusReportingEnabled } }
    }

    public var isNewLineModeEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.isNewLineModeEnabled } }
    }

    /// `Terminal.wheelSendsArrowKeys`, read per wheel event.
    public var wheelSendsArrowKeys: Bool {
        registerStateWaiter { state.withLock { $0.terminal.wheelSendsArrowKeys } }
    }

    public var applicationCursorKeysEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.applicationCursorKeysEnabled } }
    }

    public var applicationKeypadEnabled: Bool {
        registerStateWaiter { state.withLock { $0.terminal.applicationKeypadEnabled } }
    }

    /// What a frame reads of the session besides its grid, in one lock:
    /// separate reads took the session lock — and waited on the reader — up
    /// to three times a frame before the snapshot.
    public struct FrameState: Sendable {
        /// `takeBell()`: true once per ring.
        public let rangBell: Bool
        public let isSynchronizedOutputEnabled: Bool
        public let colors: FrameColors
    }

    /// Takes the bell, as `takeBell()` does.
    public func takeFrameState() -> FrameState {
        registerStateWaiter {
            state.withLock {
                FrameState(
                    rangBell: $0.terminal.takeBell(),
                    isSynchronizedOutputEnabled: $0.terminal.isSynchronizedOutputEnabled,
                    colors: FrameColors(
                        indexedPalette: $0.terminal.indexedPalette, dynamicColors: $0.terminal.dynamicColors,
                        selectionBackground: $0.terminal.selectionBackground,
                        selectionForeground: $0.terminal.selectionForeground))
            }
        }
    }

    /// Everything one render tick needs from the session, collected under a
    /// single lock acquisition instead of separate bell, command-boundary,
    /// clipboard and snapshot locks.
    public struct FrameBundle: Sendable {
        public let frameState: FrameState
        public let commandBoundary: CommandBoundaryState?
        public let clipboardRequests: [ClipboardCopyRequest]
        public let grid: Grid?
        public let hasIntegration: Bool
        public let promptRow: Int?
    }

    public func takeFrameBundle(
        takeOutputMetadata: Bool, includeGrid: Bool, includeInputLine: Bool
    ) -> FrameBundle {
        registerStateWaiter {
            state.withLock { current in
                let isSync = current.terminal.isSynchronizedOutputEnabled
                let frameState = FrameState(
                    rangBell: current.terminal.takeBell(),
                    isSynchronizedOutputEnabled: isSync,
                    colors: FrameColors(
                        indexedPalette: current.terminal.indexedPalette,
                        dynamicColors: current.terminal.dynamicColors,
                        selectionBackground: current.terminal.selectionBackground,
                        selectionForeground: current.terminal.selectionForeground))
                var boundary: CommandBoundaryState?
                var clipboardRequests: [ClipboardCopyRequest] = []
                if takeOutputMetadata {
                    let finished = current.terminal.takeFinishedCommand()
                    let records = current.terminal.commandRecords
                    let lastCompleted = finished != nil ? records.lastCompleted : nil
                    boundary = CommandBoundaryState(
                        finishedExitStatus: finished,
                        hasShellIntegration: current.terminal.hasShellIntegration,
                        isCommandRunning: current.terminal.isCommandRunning,
                        lastCompletedID: lastCompleted?.id,
                        lastCompletedExitStatus: lastCompleted?.exitStatus,
                        statusRevision: records.statusRevision)
                    while let request = current.terminal.takeClipboardCopyRequest() {
                        clipboardRequests.append(request)
                    }
                }
                let shouldSnapshot = includeGrid && !isSync
                let grid = shouldSnapshot ? current.terminal.grid : nil
                let hasIntegration = shouldSnapshot && includeInputLine ? current.terminal.hasShellIntegration : false
                let promptRow = shouldSnapshot && includeInputLine ? current.terminal.inputPromptRow : nil
                return FrameBundle(
                    frameState: frameState,
                    commandBoundary: boundary,
                    clipboardRequests: clipboardRequests,
                    grid: grid,
                    hasIntegration: hasIntegration,
                    promptRow: promptRow)
            }
        }
    }

    /// What an output batch reads of the shell's commands, in one lock.
    public struct CommandBoundaryState: Sendable {
        /// `takeFinishedCommand()`: a finished command's status, once.
        public let finishedExitStatus: Int?
        public let hasShellIntegration: Bool
        public let isCommandRunning: Bool
        public let lastCompletedID: Int?
        public let lastCompletedExitStatus: Int?
        /// `CommandRecordStore.statusRevision`, for overlays keyed on it.
        public let statusRevision: UInt64
    }

    /// Takes the finished command, as `takeFinishedCommand()` does.
    public func takeCommandBoundaryState() -> CommandBoundaryState {
        registerStateWaiter {
            state.withLock {
                let finished = $0.terminal.takeFinishedCommand()
                let records = $0.terminal.commandRecords
                let lastCompleted = finished != nil ? records.lastCompleted : nil
                return CommandBoundaryState(
                    finishedExitStatus: finished, hasShellIntegration: $0.terminal.hasShellIntegration,
                    isCommandRunning: $0.terminal.isCommandRunning,
                    lastCompletedID: lastCompleted?.id,
                    lastCompletedExitStatus: lastCompleted?.exitStatus,
                    statusRevision: records.statusRevision)
            }
        }
    }

    public func updateTheme(colors: DynamicColors, isDark: Bool) {
        registerStateWaiter {
            // Enqueue under the state lock: a later query cannot overtake a change report.
            state.withLock { current in
                let report = current.terminal.updateTheme(colors: colors, isDark: isDark)
                if !report.isEmpty { _ = enqueueWrite([report]) }
            }
        }
    }

    public var indexedPalette: IndexedPalette {
        get { registerStateWaiter { state.withLock { $0.terminal.indexedPalette } } }
        set { registerStateWaiter { state.withLock { $0.terminal.indexedPalette = newValue } } }
    }

    /// Under one lock: a get-then-set would race the reader's OSC 4 writes and
    /// could drop an override.
    public func updateIndexedPaletteDefaults(
        to newDefaults: [RGB]
    ) {
        registerStateWaiter { state.withLock { $0.terminal.indexedPalette.updateDefaults(to: newDefaults) } }
    }

    /// `ambiguous-width`, for output written from now on.
    public var ambiguousWidthIsWide: Bool {
        get { registerStateWaiter { state.withLock { $0.terminal.grid.ambiguousIsWide } } }
        set { registerStateWaiter { state.withLock { $0.terminal.grid.ambiguousIsWide = newValue } } }
    }

    public var keyboardEnhancements: KeyboardEnhancementFlags {
        registerStateWaiter { state.withLock { $0.terminal.keyboardEnhancements } }
    }

    public func takeBell() -> Bool {
        registerStateWaiter { state.withLock { $0.terminal.takeBell() } }
    }

    public var pointerShape: String? {
        registerStateWaiter { state.withLock { $0.terminal.pointerShape } }
    }
    public func updateBackingScale(_ scale: Double) {
        guard scale.isFinite, scale > 0, scale <= 8 else { return }
        registerStateWaiter { state.withLock { $0.terminal.grid.backingScale = scale } }
    }
    public var programStatuses: [String: ProgramStatus] {
        readStampedSignals { $0.programStatuses }
    }
    public var programProgress: ProgramProgress? {
        registerStateWaiter { state.withLock { $0.terminal.programProgress } }
    }
    /// Drains a pane's signals once the reader has verified who began a wait.
    /// A pending stamp leaves every edge queued. The main thread uses this
    /// and reads again on the next output, instead of spinning until the stamp.
    public func takeProgramSignalsIfReady() -> ProgramSignalSnapshot? {
        registerStateWaiter {
            state.withLock { current in
                guard !current.waitsAwaitingStamp else { return nil }
                return current.terminal.takeProgramSignals()
            }
        }
    }

    /// Program signals once the reader has stamped the waits its last slice
    /// began. Callers that can wait use this. The pane's main-thread read does
    /// not: `takeProgramSignalsIfReady` returns and tries on the next output.
    /// Past a second the signals are read anyway, and an unstamped wait reads
    /// as unverified, which raises nothing.
    private func readStampedSignals<T>(_ read: (inout Terminal) -> T) -> T {
        let deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 1_000_000_000
        while true {
            let value: T? = registerStateWaiter {
                state.withLock { current in
                    guard !current.waitsAwaitingStamp
                        || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline
                    else { return nil }
                    return read(&current.terminal)
                }
            }
            if let value { return value }
            usleep(50)
        }
    }

    public var windowTitle: String? {
        registerStateWaiter { state.withLock { $0.terminal.windowTitle } }
    }

    /// Always local, safe to spawn or restore from: the shell's OSC 7 report,
    /// once the kernel agrees a local process is there
    /// (`PTY.confirmedWorkingDirectory`); `nil` until a local report arrives.
    public var workingDirectory: String? {
        guard let reported = registerStateWaiter({ state.withLock { $0.terminal.workingDirectory } })
        else { return nil }
        return pty.confirmedWorkingDirectory(reported)
    }

    /// Informational only; never for spawning.
    public var remoteContext: RemoteContext? {
        registerStateWaiter { state.withLock { $0.terminal.remoteContext } }
    }

    /// A command other than the shell is running — what a close confirmation
    /// asks (`PTY.hasForegroundJob`).
    public var hasForegroundJob: Bool { pty.hasForegroundJob }

    public var foregroundProcessName: String? { pty.foregroundProcessName }

    /// A fresh kernel reading for an action that targets the foreground program.
    public var foregroundProgram: ForegroundProgram? { pty.readForegroundProgram(useCache: false) }

    /// Shell included, for a title bar.
    public var activeProcessName: String? { pty.activeProcessName }
    public var activeProcessEntryPoint: String? { pty.activeProcessEntryPoint }

    /// OSC 7 first (the shell's own answer); else the kernel's for the
    /// foreground group, since stock macOS zsh sends OSC 7 only to Terminal.app.
    public var currentDirectory: String? {
        workingDirectory ?? pty.currentWorkingDirectory
    }

    /// One flag, without copying the grid the way `snapshot()` would.
    public var isAlternateScreenActive: Bool {
        registerStateWaiter { state.withLock { $0.terminal.grid.isAlternateScreenActive } }
    }

    /// Safe every frame; registered as a waiter.
    public func snapshot() -> Grid {
        registerStateWaiter { state.withLock { $0.terminal.grid } }
    }

    /// A grid and the revision of its document text, read under the same lock.
    public func snapshotWithRevision() -> (grid: Grid, revision: UInt64) {
        registerStateWaiter { state.withLock { ($0.terminal.grid, $0.terminal.gridGeneration) } }
    }

    /// Marks and document coordinates can change together during a resize.
    /// Copy their value snapshots in one lock, then filter outside it.
    public func snapshotWithCommands() -> (grid: Grid, records: CommandRecordStore) {
        registerStateWaiter { state.withLock { ($0.terminal.grid, $0.terminal.commandRecords) } }
    }

    public func visibleScreenSnapshot() -> Grid.VisibleScreen {
        registerStateWaiter { state.withLock { $0.terminal.grid.visibleScreen } }
    }

    public var isCommandRunning: Bool {
        registerStateWaiter { state.withLock { $0.terminal.isCommandRunning } }
    }

    public var hasShellIntegration: Bool {
        registerStateWaiter { state.withLock { $0.terminal.hasShellIntegration } }
    }

    public var promptEndPosition: (row: Int, column: Int)? {
        registerStateWaiter { state.withLock { $0.terminal.promptEndPosition } }
    }

    public var historySuggestion: HistorySuggestion? {
        registerStateWaiter { state.withLock { $0.terminal.historySuggestion } }
    }

    public var directoryCompletion: DirectoryCompletion? {
        registerStateWaiter { state.withLock { $0.terminal.directoryCompletion } }
    }

    public var commandRecords: CommandRecordStore {
        registerStateWaiter { state.withLock { $0.terminal.commandRecords } }
    }

    public func clearCommandRecords() {
        registerStateWaiter { state.withLock { $0.terminal.clearCommandRecords() } }
    }

    public func takeFinishedCommand() -> Int? {
        registerStateWaiter { state.withLock { $0.terminal.takeFinishedCommand() } }
    }

    public func takeClipboardCopyRequest() -> ClipboardCopyRequest? {
        registerStateWaiter { state.withLock { $0.terminal.takeClipboardCopyRequest() } }
    }
}
