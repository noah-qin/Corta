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
import Testing

@testable import Corta

/// The two things OSC 133 marks make possible that Corta was not yet
/// doing: taking the last command's output without selecting it by hand, and
/// navigating to the commands that *failed* rather than to every command.
struct CommandOutputTests {
    /// A terminal with real `OSC 133` marks, driven the way a shell with
    /// integration configured drives them: `A` at each prompt, `D;status`
    /// when the command finishes.
    /// One command a test session runs: its line, its output rows and its status.
    private struct Run {
        var command: String
        var output: [String]
        var status: Int
        init(_ command: String, _ output: [String], _ status: Int) {
            self.command = command; self.output = output; self.status = status
        }
    }

    private static func session(commands: [Run]) -> Terminal {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 500)
        for entry in commands {
            terminal.feed(Array("\u{1B}]133;A\u{7}$ \(entry.command)\r\n".utf8))
            terminal.feed(Array("\u{1B}]133;C\u{7}".utf8))
            for line in entry.output { terminal.feed(Array("\(line)\r\n".utf8)) }
            terminal.feed(Array("\u{1B}]133;D;\(entry.status)\u{7}".utf8))
        }
        // The prompt now waiting for input, as a real shell would print it.
        terminal.feed(Array("\u{1B}]133;A\u{7}$ ".utf8))
        return terminal
    }

    @Test func contextCommandUsesClickedOutputInsteadOfLastCommand() throws {
        let terminal = Self.session(commands: [
            Run("echo one", ["one"], 0), Run("echo two", ["two"], 0),
        ])
        let records = terminal.commandRecords.records
        let first = try #require(records.first)
        let second = try #require(records.dropFirst().first)
        let clicked = try #require(PaneCommands.command(at: first.outputStartRow!, records: records))
        #expect(clicked.id == first.id)
        #expect(PaneShellIntegration.commandOutputText(grid: terminal.grid, record: clicked) == "one")
        #expect(PaneCommands.command(at: second.outputStartRow!, records: records)?.id == second.id)
        #expect(PaneCommands.command(at: first.promptRow, records: records) == nil)
        #expect(PaneCommands.command(at: second.endRow!, records: records) == nil)
        #expect(PaneCommands.command(at: 0, records: []) == nil)
    }

    /// Menu validation asks only whether there is output; it must agree
    /// with the text it no longer builds.
    @Test("the cheap output check agrees with the output text")
    func hasCommandOutputAgreesWithTheText() throws {
        let terminal = Self.session(commands: [
            Run("echo one", ["one"], 0), Run("true", [], 0), Run("blank", ["   ", ""], 0),
            Run("long", (0..<80).map { "line\($0)" }, 0),
        ])
        for record in terminal.commandRecords.records {
            let text = PaneShellIntegration.commandOutputText(grid: terminal.grid, record: record)
            #expect(
                PaneShellIntegration.hasCommandOutput(grid: terminal.grid, record: record) == (text != nil),
                "record \(record.id)")
        }
        #expect(!PaneShellIntegration.hasCommandOutput(grid: terminal.grid, record: nil))
    }

    // MARK: - Marks

    @Test("prompt rows and failed prompt rows are both found")
    func marksAreRecorded() {
        let terminal = Self.session(commands: [
            Run("true", ["ok"], 0),
            Run("false", ["boom"], 1),
        ])
        let grid = terminal.grid
        #expect(grid.promptRows.count == 3)  // two commands plus the live prompt
        #expect(grid.failedPromptRows.count == 1)
        #expect(grid.failedPromptRows.first == grid.promptRows[1])
    }

    @Test("a session where nothing failed has no failed prompts")
    func noFailuresMeansNoRows() {
        let terminal = Self.session(commands: [Run("true", ["ok"], 0)])
        #expect(terminal.grid.failedPromptRows.isEmpty)
    }

    // MARK: - The last command's output

    @Test("the last command's output is the rows between the two prompts")
    func lastOutputIsBetweenPrompts() throws {
        let terminal = Self.session(commands: [
            Run("echo one", ["one"], 0),
            Run("echo two", ["two", "and more"], 0),
        ])
        let text = try #require(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(text.contains("two"))
        #expect(text.contains("and more"))
        // Not the command line itself, and not the earlier command's output.
        #expect(!text.contains("echo two"))
        #expect(!text.contains("one"))
    }

    /// The output can be longer than the screen — that is the case the
    /// feature exists for, because selecting it by hand means dragging into
    /// the scrollback.
    @Test("output that has scrolled into the history is still taken whole")
    func outputSpanningTheScrollback() throws {
        let lines = (0..<80).map { "line\($0)" }
        let terminal = Self.session(commands: [
            Run("short", ["ignored"], 0),
            Run("long", lines, 0),
        ])
        let text = try #require(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(text.contains("line0"))
        #expect(text.contains("line79"))
        #expect(!text.contains("ignored"))
    }

    /// **The `OSC 133 ; C` closure.** With a two-line prompt the guess "one
    /// row after the prompt" takes a row of what the user *typed*; the `C`
    /// mark says where the output really starts, and the range now uses it.
    @Test("a two-line prompt does not leak its second line into the output")
    func twoLinePromptsAreExact() throws {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 200)
        // A prompt that spans two rows, as a `%~` on its own line above the
        // `$` does — the shape powerlevel10k and friends print.
        terminal.feed(Array("\u{1B}]133;A\u{7}~/src\r\n$ echo hi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;C\u{7}".utf8))
        terminal.feed(Array("hi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;D;0\u{7}\u{1B}]133;A\u{7}$ ".utf8))

        let text = try #require(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == "hi")
        #expect(!text.contains("echo hi"))
        #expect(!text.contains("~/src"))
    }

    /// A shell whose integration emits `A` and `D` but not `C` still works,
    /// on the documented one-row-after-the-prompt fallback.
    @Test("a shell that emits no C mark falls back")
    func fallbackWithoutOutputMark() throws {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 200)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ echo hi\r\nhi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;D;0\u{7}\u{1B}]133;A\u{7}$ ".utf8))
        let text = try #require(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(text.contains("hi"))
    }

    /// An output-start mark is a mark and is not a prompt: jumping to one
    /// would land the viewport a line below where the user asked to be.
    @Test("an output mark is not a prompt")
    func outputMarksAreNotPrompts() {
        let terminal = Self.session(commands: [Run("echo hi", ["hi"], 0)])
        let grid = terminal.grid
        #expect(grid.outputStartRows.count == 1)
        #expect(!grid.promptRows.contains(grid.outputStartRows[0]))
        #expect(LineMark.outputStart.isPrompt == false)
    }

    /// **Scrolled back, the command being read is the one that is copied.**
    /// A command has to have scrolled off the bottom before anyone scrolls to
    /// it, and taking the last one there would copy something not on screen.
    @Test("scrolled into the history, the visible command's output is taken")
    func scrolledViewportSelectsItsOwnCommand() throws {
        var terminal = Terminal(rows: 6, columns: 40, scrollbackLimit: 500)
        for index in 0..<6 {
            terminal.feed(Array("\u{1B}]133;A\u{7}$ run\(index)\r\n".utf8))
            terminal.feed(Array("\u{1B}]133;C\u{7}".utf8))
            for line in 0..<4 { terminal.feed(Array("out\(index)-\(line)\r\n".utf8)) }
            terminal.feed(Array("\u{1B}]133;D;0\u{7}".utf8))
        }
        terminal.feed(Array("\u{1B}]133;A\u{7}$ ".utf8))
        let grid = terminal.grid

        let latest = try #require(
            PaneShellIntegration.commandOutput(in: grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(latest.contains("out5-0"))

        // Scrolled up far enough that an earlier command fills the viewport.
        let scrolled = try #require(
            PaneShellIntegration.commandOutput(in: grid, records: terminal.commandRecords, scrollOffset: 18))
        #expect(!scrolled.contains("out5-0"))
        #expect(scrolled.contains("out"))
    }

    /// No marks at all is a shell with no integration configured; marks but
    /// no completed command is a fresh prompt. Neither is an error and
    /// neither invents an answer.
    @Test("no completed command means no output, not a guess")
    func nothingToCopy() {
        var bare = Terminal(rows: 24, columns: 40, scrollbackLimit: 100)
        bare.feed(Array("$ ls\r\nfile\r\n".utf8))
        #expect(bare.grid.promptRows.isEmpty)
        #expect(PaneShellIntegration.commandOutput(in: bare.grid, records: bare.commandRecords, scrollOffset: 0) == nil)

        var fresh = Terminal(rows: 24, columns: 40, scrollbackLimit: 100)
        fresh.feed(Array("\u{1B}]133;A\u{7}$ ".utf8))
        #expect(
            PaneShellIntegration.commandOutput(in: fresh.grid, records: fresh.commandRecords, scrollOffset: 0) == nil)
    }

    /// A command that printed nothing has an empty range, not a range over
    /// the next prompt.
    @Test("a command that printed nothing yields no output")
    func silentCommand() {
        let terminal = Self.session(commands: [Run("true", [], 0)])
        #expect(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0)
                == nil)
    }

    // MARK: - Command line text recovery

    /// `commandLineText` reads the literal command back from the grid using
    /// `promptEndColumn` — the "Fill"/"Run" half of Command History search.
    @Test("the command line is read back from between B and the output")
    func commandLineTextIsRecoveredFromTheGrid() throws {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 200)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ \u{1B}]133;B\u{7}echo hi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;C\u{7}hi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;D;0\u{7}\u{1B}]133;A\u{7}$ ".utf8))
        let record = try #require(terminal.commandRecords.records.first)
        let text = PaneShellIntegration.commandLineText(grid: terminal.grid, record: record)
        #expect(text == "echo hi")
    }

    /// No `B` mark on the prompt's own row means no honest starting column —
    /// `commandLineText` refuses rather than guessing one.
    @Test("no B mark on the prompt row means no recoverable command line")
    func commandLineTextIsNilWithoutAPromptEndColumn() throws {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 200)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ echo hi\r\nhi\r\n".utf8))
        terminal.feed(Array("\u{1B}]133;D;0\u{7}\u{1B}]133;A\u{7}$ ".utf8))
        let record = try #require(terminal.commandRecords.records.first)
        #expect(PaneShellIntegration.commandLineText(grid: terminal.grid, record: record) == nil)
    }

    @Test func exitStatusesAndAlternateScreenIsolation() throws {
        var terminal = Terminal(rows: 24, columns: 40, scrollbackLimit: 200)
        for (command, output, suffix) in [
            ("ok", "ok-out", ";0"), ("intr", "intr-out", ";130"), ("fail", "fail-out", ";2"),
            ("missing", "miss-out", ""),
        ] {
            terminal.feed(Array("\u{1B}]133;A\u{7}$ \(command)\r\n\u{1B}]133;C\u{7}\(output)\r\n".utf8))
            terminal.feed(Array("\u{1B}]133;D\(suffix)\u{7}".utf8))
        }
        terminal.feed(Array("\u{1B}[?1049halt-noise\r\n\u{1B}[?1049l\u{1B}]133;A\u{7}$ ".utf8))
        let finished = terminal.commandRecords.records.filter { !$0.isRunning }
        #expect(finished.map(\.exitStatus) == [0, 130, 2, nil])
        #expect(finished.map(\.didFail) == [false, false, true, false])
        try #require(finished.count == 4)
        #expect(finished.filter(\.didFail).map(\.promptRow) == [finished[2].promptRow])
        #expect(terminal.grid.failedPromptRows == [finished[1].promptRow, finished[2].promptRow])
        #expect(terminal.grid.line(atAbsoluteRow: finished[1].promptRow)?.mark == .promptInterrupted)
        #expect(terminal.grid.line(atAbsoluteRow: finished[2].promptRow)?.mark == .promptFailed)
        let last = try #require(
            PaneShellIntegration.commandOutput(in: terminal.grid, records: terminal.commandRecords, scrollOffset: 0))
        #expect(last.contains("miss-out") && !last.contains("alt-noise"))
    }

    @Test func reflowPreservesFailedMarkAndEvictionDropsOutput() throws {
        var terminal = Terminal(rows: 8, columns: 40, scrollbackLimit: 20)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ broken\r\n\u{1B}]133;C\u{7}boom-detail\r\n\u{1B}]133;D;2\u{7}".utf8))
        terminal.feed(Array("\u{1B}]133;A\u{7}$ ".utf8))
        terminal.resize(rows: 8, columns: 20)
        terminal.resize(rows: 8, columns: 40)
        let remapped = try #require(terminal.commandRecords.records.first)
        #expect(terminal.grid.failedPromptRows.count == 1)
        let afterReflow = try #require(
            PaneShellIntegration.commandOutputText(grid: terminal.grid, record: remapped))
        #expect(afterReflow.contains("boom-detail"))
        for index in 0..<40 { terminal.feed(Array("filler-\(index)\r\n".utf8)) }
        #expect(PaneShellIntegration.commandOutputText(grid: terminal.grid, record: remapped) == nil)
    }
}

/// The commands' place in the one table the menus, palette and config file
/// all read.
@MainActor
struct CommandOutputWiringTests {
    @Test func theThreeCommandsExist() {
        for command in [
            TerminalCommand.previousFailedCommand, .nextFailedCommand, .copyLastCommandOutput,
        ] {
            #expect(!command.title.isEmpty)
            #expect(command.category == .view)
        }
    }

    /// ⇧⌘↑/↓ narrow the ⌘↑/↓ gesture to the commands that failed; copying
    /// the output ships unbound because it overwrites the clipboard and there
    /// is no key that reads as "do that".
    @Test func failedCommandJumpsSitNextToTheOrdinaryOnes() {
        #expect(
            TerminalCommand.previousFailedCommand.defaultShortcut
                == Shortcut.parse("shift+cmd+up"))
        #expect(
            TerminalCommand.nextFailedCommand.defaultShortcut == Shortcut.parse("shift+cmd+down"))
        #expect(TerminalCommand.copyLastCommandOutput.defaultShortcut == nil)
    }

    @Test func allThreeAreInTheShellMenu() throws {
        let menu = try #require(NSApp.mainMenu)
        let shell = try #require(
            menu.items.first { $0.title == L10n.text("menu.shell") || $0.title == "Shell" }?.submenu)
        for command in [
            TerminalCommand.previousFailedCommand, .nextFailedCommand, .copyLastCommandOutput,
        ] {
            #expect(shell.descendantItems.contains { $0.action == command.action })
        }
    }
}
