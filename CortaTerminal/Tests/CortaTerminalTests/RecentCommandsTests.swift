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
import Testing

@testable import CortaTerminal

@Suite
struct RecentCommandsTests {
    private func mark(_ value: String) -> String { "\u{1B}]133;\(value)\u{7}" }

    private func command(_ status: String) -> [UInt8] {
        Array((mark("A") + "$ build\r\n" + mark("C") + mark(status)).utf8)
    }

    @Test func separatesInterruptionsUnknownRunningAndWaitingPrompt() throws {
        var terminal = Terminal()
        for status in ["D;0", "D;1", "D;130", "D", "D;", "D;invalid", "D;2;aid=0"] {
            terminal.feed(command(status))
        }
        terminal.feed(Array(mark("A").utf8))
        let summary = terminal.recentCommands
        #expect(summary.succeeded == 1)
        #expect(summary.interrupted == 1)
        #expect(summary.unknown == 3)
        #expect(summary.failures.map(\.status) == [2, 1])
        #expect(summary.failures.map(\.id) == [6, 1])
        #expect(summary.hasHistory && !summary.limited && !summary.running)
        let missing = try #require(terminal.commandRecords.records.first(where: { $0.id == 3 }))
        #expect(missing.exitStatus == nil)
        #expect(!missing.didFail && !missing.isRunning)
        let interrupted = try #require(terminal.commandRecords.records.first(where: { $0.id == 2 }))
        #expect(interrupted.exitStatus == 130 && !interrupted.didFail)
        terminal.feed(Array(mark("C").utf8))
        #expect(terminal.recentCommands.running)
        #expect(terminal.recentCommands.unknown == 3)
    }

    @Test func malformedAndOutOfRangeReportsNeverInventFailure255() {
        var terminal = Terminal()
        for status in ["D;255", "D;256", "D;999invalid", "D;0x10", "D;" + String(repeating: "9", count: 512)] {
            terminal.feed(command(status))
        }
        let summary = terminal.recentCommands
        #expect(summary.failures.map(\.id) == [0])
        #expect(summary.failures.first?.status == 255)
        #expect(summary.unknown == 4)
        #expect(summary.succeeded == 0)
    }

    @Test func absentIntegrationOrHistoryIsNotSuccess() {
        var terminal = Terminal(commandHistoryLimit: 0)
        terminal.feed(Array("error: failed\r\n".utf8))
        #expect(!terminal.recentCommands.hasHistory)
        #expect(terminal.recentCommands.failures.isEmpty)
        terminal.feed(command("D;12"))
        #expect(terminal.hasShellIntegration)
        #expect(!terminal.recentCommands.hasHistory)
        #expect(terminal.recentCommands.succeeded == 0)
    }

    @Test func unknownAlternateFinishNeedsThePromptAndStaysUnknown() {
        var terminal = Terminal()
        terminal.feed(Array((mark("A") + "\r\n" + mark("C") + "\u{1b}[?1049h" + mark("D")).utf8))
        #expect(terminal.isCommandRunning)
        #expect(terminal.recentCommands.unknown == 0)
        terminal.feed(Array(mark("A").utf8))
        #expect(!terminal.isCommandRunning)
        #expect(terminal.recentCommands.unknown == 1)
        #expect(terminal.recentCommands.succeeded == 0)
        #expect(terminal.takeFinishedCommand() == 0)
    }

    @Test func unchangedTimeAndIDStillCannotMatchAfterClear() throws {
        var history = CommandRecordStore(capacity: 2)
        let time = Date(timeIntervalSinceReferenceDate: 0)
        func record() -> RecentCommands {
            history.begin(promptRow: 0, workingDirectory: nil, at: time)
            history.finish(exitStatus: 1, endRow: 1, at: time)
            return RecentCommands(history, running: false, integrated: true)
        }
        let before = try #require(record().failures.first)
        history.clear()
        let after = try #require(record().failures.first)
        #expect(before.id == after.id && before.endedAt == after.endedAt)
        #expect(before != after)
    }

    @Test(arguments: [true, false])
    func resetInvalidatesResultsEvenWhenTheNumberIsReused(reset: Bool) throws {
        var terminal = Terminal()
        terminal.feed(command("D;1"))
        let first = try #require(terminal.recentCommands.failures.first)
        #expect(terminal.failureOffset(for: first) == 0)
        if reset { terminal.feed(Array("\u{1b}c".utf8)) } else { terminal.clearCommandRecords() }
        terminal.feed(command("D;1"))
        let second = try #require(terminal.recentCommands.failures.first)
        #expect(first.id == second.id)
        #expect(terminal.failureOffset(for: first) == nil)
        #expect(terminal.failureOffset(for: second) == 0)
    }

    @Test func historyEvictionAndScrollbackEvictionAreSeparate() throws {
        var byRecord = Terminal(commandHistoryLimit: 1)
        byRecord.feed(command("D;1"))
        let old = try #require(byRecord.recentCommands.failures.first)
        byRecord.feed(command("D;4"))
        #expect(byRecord.grid.line(0).mark == .promptFailed)
        #expect(byRecord.recentCommands.limited)
        #expect(byRecord.failureOffset(for: old) == nil)

        var byRow = Terminal(rows: 3, columns: 15, scrollbackLimit: 2)
        byRow.feed(command("D;2"))
        let dropped = try #require(byRow.recentCommands.failures.first)
        byRow.feed(Array(String(repeating: "\r\n", count: 9).utf8))
        #expect(byRow.recentCommands.failures == [dropped])
        #expect(byRow.failureOffset(for: dropped) == nil)
    }

    @Test func erasedOrReusedRowsAndAlternateScreensNeverRedirect() throws {
        var terminal = Terminal()
        terminal.feed(command("D;1"))
        let target = try #require(terminal.recentCommands.failures.first)
        terminal.feed(Array("\u{1b}[?1049h".utf8))
        #expect(terminal.failureOffset(for: target) == nil)
        terminal.feed(Array("\u{1b}[?1049l".utf8))
        #expect(terminal.failureOffset(for: target) == 0)
        terminal.feed(Array("\u{1b}[H\u{1b}[2J".utf8))
        #expect(terminal.failureOffset(for: target) == nil)
        terminal.feed(command("D;1"))
        #expect(terminal.failureOffset(for: target) == nil)
        let new = try #require(terminal.recentCommands.failures.first)
        #expect(terminal.failureOffset(for: new) == 0)
    }

    @Test func followsAReflowedPromptIntoScrollback() throws {
        var terminal = Terminal(rows: 5, columns: 30)
        terminal.feed(Array("base\r\n".utf8))
        terminal.feed(command("D;9"))
        let target = try #require(terminal.recentCommands.failures.first)
        terminal.feed(Array(String(repeating: "long diagnostic line\r\n", count: 9).utf8))
        terminal.resize(rows: 5, columns: 12)
        let offset = try #require(terminal.failureOffset(for: target))
        #expect(offset > 0)
        let row = terminal.grid.scrollback.totalPushed - offset
        #expect(terminal.grid.line(atAbsoluteRow: row)?.mark == .promptFailed)
    }

    @Test func clearingHistoryDoesNotMarkACompleteSnapshotLimited() throws {
        var terminal = Terminal()
        terminal.feed(command("D;1"))
        terminal.clearCommandRecords()
        terminal.feed(command("D;1"))
        let summary = terminal.recentCommands
        #expect(summary.failures.count == 1)
        #expect(!summary.limited)
        #expect(summary.hasHistory)
    }

    @Test(arguments: [0, 1, 512, 10_000])
    func commandLimitAndClearLeaveScrollbackIndependent(limit: Int) {
        var terminal = Terminal(rows: 3, columns: 16, scrollbackLimit: 8, commandHistoryLimit: limit)
        for _ in 0..<(limit + 4) { terminal.feed(command("D;1")) }
        let records = terminal.commandRecords.records
        #expect(records.count == limit)
        #expect(records.first?.id == (limit == 0 ? nil : 4))
        let before = terminal.grid
        #expect(before.scrollback.count > 0)
        let target = terminal.recentCommands.failures.first
        #expect((target == nil) == (limit == 0))
        terminal.clearCommandRecords()
        #expect(terminal.commandRecords.records.isEmpty)
        #expect(terminal.recentCommands.failures.isEmpty)
        #expect(terminal.grid.scrollback.count == before.scrollback.count)
        for row in before.documentRowRange {
            #expect(terminal.grid.documentLine(row) == before.documentLine(row))
        }
        if let target { #expect(terminal.resolveFailure(for: target) == nil) }
    }

    @Test func honorsAnExplicitSummaryLimitForLargeHistories() {
        var terminal = Terminal(commandHistoryLimit: 10_000)
        for _ in 0..<700 { terminal.feed(command("D;1")) }
        let summary = terminal.recentCommands
        #expect(summary.limited)
        #expect(summary.failures.count == RecentCommands.limit)
        #expect(summary.failures.first?.id == 699)
        #expect(summary.failures.last?.id == 700 - RecentCommands.limit)
        #expect(terminal.commandRecords.records.count == 700)
    }
}
