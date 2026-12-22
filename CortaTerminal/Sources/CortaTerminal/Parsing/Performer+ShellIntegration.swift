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

/// OSC 133 — shell integration: the shell states command boundaries instead
/// of Corta guessing them. `A` prompt start, `B` prompt end (typing begins),
/// `C` output begins, `D` finished (`;<status>`).
///
/// Only a bounded exit status is read from the payload (`SECURITY.md` §2.1);
/// `aid=`/`cl=` are ignored — unparsed is unexploitable.
extension Performer {
    mutating func shellIntegration(_ payload: ArraySlice<UInt8>) {
        guard let kind = payload.first else { return }
        if grid.isAlternateScreenActive {
            // A crashed TUI cannot restore the main screen. An integrated
            // shell can still end a command known to have started on main.
            // Finish metadata against the parked main grid without marking
            // or switching the alternate canvas. Other alt-screen marks stay inert.
            // A live TUI can print a stray `D` (a log in `less -R`), so it is
            // only held until the shell's own next prompt `A` confirms it:
            // every integration script sends `D` then `A` from its prompt hook.
            if kind == 0x44, state.isCommandRunning, state.commandExitStatus == nil {
                state.pendingAlternateScreenFinish = Self.finish(payload)
            } else if kind == 0x41, let pending = state.pendingAlternateScreenFinish,
               state.isCommandRunning, state.commandExitStatus == nil,
               let main = grid.suspendedMain?.grid {
                state.pendingAlternateScreenFinish = nil
                state.historySuggestion = nil
                let status = pending.status
                state.isCommandRunning = false
                state.promptAwaitsRepaint = false
                state.commandExitStatus = status
                state.finishedCommandExitStatus = status
                state.bracketedPasteEnabled = false
                state.keyboardProtocol = KeyboardProtocolStack()
                state.programSignals.endCommand(exitStatus: status)
                state.commandRecords.finish(exitStatus: pending.reported,
                    endRow: main.absoluteRow(ofScreenRow: main.cursor.row), at: Date())
            }
            return
        }
        state.pendingAlternateScreenFinish = nil
        if (0x41...0x44).contains(kind) { state.historySuggestion = nil }
        switch kind {
        case 0x41: promptStarted()
        case 0x42: commandLineStarted()
        case 0x43: outputStarted()
        case 0x44: commandFinished(payload)
        default: break
        }
    }

    /// `A` — prompt start.
    private mutating func promptStarted() {
        state.directoryCompletion = nil
        state.programSignals.promptStarted(commandRunning: state.isCommandRunning)
        let row = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        // Nothing ran at the last prompt — no `C`, no `D` — so this is that
        // prompt again: redrawn after an empty line, or fish 4's own mark
        // beside a hook's. A new record here was a phantom command.
        let nothingRan =
            state.promptRow != nil && !state.isCommandRunning && state.commandExitStatus == nil
        state.promptRow = row
        state.commandExitStatus = nil
        state.promptAwaitsRepaint = false
        state.sawPromptEnd = false
        // Until this prompt's own 'B', a `cd` must not read the last one's.
        state.promptEndColumn = nil
        grid.setMark(.prompt, atAbsoluteRow: row)
        let directory = verifiesCommandDirectories ? nil : state.workingDirectory
        if nothingRan {
            state.commandRecords.movePrompt(
                to: row, workingDirectory: directory,
                host: state.remoteContext?.host, at: Date())
        } else {
            state.commandRecords.begin(
                promptRow: row, workingDirectory: directory,
                host: state.remoteContext?.host, at: Date())
        }
        if verifiesCommandDirectories, state.remoteContext == nil,
            let path = state.workingDirectory, let record = state.commandRecords.last
        {
            pendingCommandDirectory = (record.id, path)
        }
    }

    /// `B` — command line starts.
    private mutating func commandLineStarted() {
        // The prompt an erase wiped, repainted: it is where its `B` lands.
        if state.promptAwaitsRepaint {
            state.promptAwaitsRepaint = false
            movePromptToCursor()
        }
        state.sawPromptEnd = true
        // Only when 'B' is on the same row as 'A'; a multi-line prompt
        // under-estimates, the safe direction for an app-initiated `cd`.
        if state.promptRow == grid.absoluteRow(ofScreenRow: grid.cursor.row) {
            state.promptEndColumn = grid.cursor.column
            state.commandRecords.markPromptEnd(column: grid.cursor.column)
        }
    }

    /// `C` — the command is running, and its output starts here.
    private mutating func outputStarted() {
        if !state.isCommandRunning { state.programSignals.beginCommand() }
        state.directoryCompletion = nil
        state.isCommandRunning = true
        state.shellMarksOutputStart = true
        state.promptAwaitsRepaint = false
        let outputRow = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        state.outputStartRow = outputRow
        state.commandRecords.markOutputStart(outputRow)
        // A command that printed nothing leaves the next prompt here; the
        // prompt mark wins.
        if grid.line(atAbsoluteRow: outputRow)?.mark.isPrompt != true {
            grid.setMark(.outputStart, atAbsoluteRow: outputRow)
        }
    }

    /// `D` — the command finished.
    private mutating func commandFinished(_ payload: ArraySlice<UInt8>) {
        // Bracketed paste is the shell's to turn on, and only its line
        // editor does it, after `D` — zsh and bash after `A`, fish before
        // it. A command's own output can turn it on as well (`cat` of a
        // file holding `ESC [ ? 2004 h`), which silences the multi-line
        // paste warning under a shell that never reads the markers, such
        // as macOS's bash 3.2. Each finished command clears it.
        state.bracketedPasteEnabled = false
        // A program that pushed keyboard-protocol flags on the main
        // screen and died (a crash, SIGKILL) never popped them, and the
        // shell's line editor would get `CSI 99;5u` for Ctrl-C. Shells
        // that use the protocol push again for their next prompt, after
        // `D`.
        if !grid.isAlternateScreenActive {
            state.keyboardProtocol = KeyboardProtocolStack()
        }
        // One outcome per prompt. A second `D`, or one on the prompt's own
        // row before anything ran, is a doubled hook — fish 4 marks its
        // prompts itself, and a hook's `D` after fish's `A` closed a phantom
        // command with the last one's status. "Before anything ran" needs a
        // shell that sends `C`: without one, `clear` puts the cursor back
        // on a top-row prompt and a real command's `D` looks the same.
        let cursorRow = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        let nothingRan =
            state.shellMarksOutputStart && !state.isCommandRunning
            && state.promptRow == cursorRow
        if state.commandExitStatus != nil || nothingRan {
            return
        }
        state.isCommandRunning = false
        state.promptAwaitsRepaint = false
        let finish = Self.finish(payload)
        let status = finish.status
        state.programSignals.endCommand(exitStatus: status)
        state.commandExitStatus = status
        state.finishedCommandExitStatus = status
        // Only a row still holding its prompt: `clear` erased the one it
        // was typed on, and colouring that drew a rule down an empty row.
        if let row = state.promptRow, grid.line(atAbsoluteRow: row)?.mark.isPrompt == true {
            grid.setMark(
                status == 0 ? .promptSucceeded : status == 130 ? .promptInterrupted : .promptFailed, atAbsoluteRow: row)
        }
        let endRow = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        state.commandRecords.finish(exitStatus: finish.reported, endRow: endRow, at: Date())
    }

    /// Nothing has run at the current prompt: no `C`, no `D` since its `A`.
    private var promptIsWaiting: Bool {
        !grid.isAlternateScreenActive && state.promptRow != nil && !state.isCommandRunning
            && state.commandExitStatus == nil
    }

    /// ED 2 at a waiting prompt — zsh's and bash's ⌃L — erases its mark, and
    /// the shell repaints it with no new `A`, so the next command's outcome
    /// had nowhere to land. The prompt moves on the repaint's `B`, not now:
    /// `ESC[2J ESC[H` erases before the cursor reaches the row the prompt is
    /// redrawn on. Only a repainting prompt sends `B`, never a running
    /// command, so this needs no sign that the shell sends `C`.
    mutating func promptErased() {
        if promptIsWaiting { state.promptAwaitsRepaint = true }
    }

    /// The ready editor's rows moved to the top without a shell repaint.
    /// Its prompt end remains valid, including when the cursor is mid-input.
    mutating func screenClearedByUser() {
        guard promptIsWaiting, state.sawPromptEnd else { return }
        let column = state.promptEndColumn
        let row = grid.absoluteRow(ofScreenRow: 0)
        state.promptRow = row
        state.promptAwaitsRepaint = false
        grid.setMark(.prompt, atAbsoluteRow: row)
        let prior = state.commandRecords.last
        state.commandRecords.movePrompt(
            to: row, workingDirectory: verifiesCommandDirectories ? prior?.workingDirectory : state.workingDirectory,
            host: verifiesCommandDirectories ? prior?.host : state.remoteContext?.host, at: Date())
        if let column { state.commandRecords.markPromptEnd(column: column) }
    }

    private mutating func movePromptToCursor() {
        let row = grid.absoluteRow(ofScreenRow: grid.cursor.row)
        state.promptRow = row
        state.promptEndColumn = nil
        grid.setMark(.prompt, atAbsoluteRow: row)
        let prior = state.commandRecords.last
        state.commandRecords.movePrompt(
            to: row, workingDirectory: verifiesCommandDirectories ? prior?.workingDirectory : state.workingDirectory,
            host: verifiesCommandDirectories ? prior?.host : state.remoteContext?.host, at: Date())
    }

    private static func finish(_ payload: ArraySlice<UInt8>) -> PerformerState.Finish {
        guard payload.dropFirst().first == 0x3B else { return .init(reported: nil) }
        var status = 0
        var sawDigit = false
        for byte in payload.dropFirst(2) {
            if byte == 0x3B { break }
            guard byte >= 0x30, byte <= 0x39 else { return .init(reported: nil) }
            sawDigit = true
            // Saturate outside the valid range. An arbitrarily long
            // status cannot overflow or be mistaken for a reported 255.
            status = min(256, status * 10 + Int(byte - 0x30))
        }
        return .init(reported: sawDigit ? status : nil)
    }
}
