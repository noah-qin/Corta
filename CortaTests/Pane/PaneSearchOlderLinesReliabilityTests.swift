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
import Synchronization
import Testing

@testable import Corta
@testable import CortaTerminal

/// Regressions for regex continuation provenance, stale matches, late batches,
/// and budget limits (B06).
@MainActor
@Suite(.serialized)
struct PaneSearchOlderLinesReliabilityTests {
    private func makeHost() -> SearchTestHost {
        let host = SearchTestHost()
        host.terminal = Terminal(rows: 6, columns: 40, scrollbackLimit: 200)
        return host
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = SuspendingClock.now + .seconds(5) * testTimeoutScale
        while !condition() {
            if SuspendingClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test("live screen overwrite before searchOlderLines never retains stale matches")
    func liveScreenOverwriteDropsStaleMatches() async throws {
        let host = makeHost()
        defer { host.search.close() }
        host.print("OLD_HIT_TOP\r\n")
        for idx in 0..<25 { host.print("filler \(idx)\r\n") }
        host.print("LIVE_HIT")

        host.search.show()
        host.search.regex = true
        host.search.regexTimeBudget = .seconds(5)
        let field = try #require(host.search.field)
        field.stringValue = "OLD_HIT_TOP|LIVE_HIT"

        let initial = PaneSearch.sweep(
            field.stringValue, in: host.terminal.grid, caseSensitive: false, regex: true)
        let resume = host.terminal.grid.documentRowRange.lowerBound + 5
        host.search.noteOlderSearch(
            .init(matches: initial.matches, status: .incomplete, resumeRow: resume),
            totalPushed: host.terminal.grid.scrollback.totalPushed)

        // Overwrite the live screen in place (growth == 0).
        host.print("\r\u{1B}[2KREPLACED")

        host.search.searchOlderLines()
        #expect(await waitUntil { host.search.task == nil })

        let expected = Search.findRegex(field.stringValue, in: host.terminal.grid).matches
        #expect(host.search.matches == expected)
    }

    @Test("clear scrollback before searchOlderLines resets continuation cleanly")
    func clearScrollbackResetsOlderSearch() async throws {
        let host = makeHost()
        defer { host.search.close() }
        host.print("HIT_OLD\r\n")
        for idx in 0..<20 { host.print("line \(idx)\r\n") }

        host.search.show()
        host.search.regex = true
        host.search.regexTimeBudget = .seconds(5)
        let field = try #require(host.search.field)
        field.stringValue = "HIT_OLD"

        let initial = PaneSearch.sweep("HIT_OLD", in: host.terminal.grid, caseSensitive: false, regex: true)
        host.search.noteOlderSearch(
            .init(matches: initial.matches, status: .incomplete, resumeRow: 1),
            totalPushed: host.terminal.grid.scrollback.totalPushed)

        host.print("\u{1B}[3Jclean screen")

        host.search.searchOlderLines()
        #expect(await waitUntil { host.search.task == nil })
        #expect(host.search.matches.isEmpty)
    }

    @Test("late background refresh after session switch is discarded")
    func lateBackgroundRefreshAfterSessionSwitchIsIgnored() async throws {
        let host = makeHost()
        defer { host.search.close() }
        host.print("SESSION_A_HIT\r\n")

        host.search.show()
        let field = try #require(host.search.field)
        field.stringValue = "SESSION_A_HIT"

        let entered = Mutex(false)
        let release = Mutex(false)
        let gateOnce = Mutex(true)
        host.search.sweepGate = {
            if gateOnce.withLock({ let first = $0; $0 = false; return first }) {
                entered.withLock { $0 = true }
                while !release.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
            }
        }
        host.search.scheduleBackgroundRefresh()
        #expect(await waitUntil { entered.withLock { $0 } })

        host.searchSessionID = UUID()
        release.withLock { $0 = true }
        #expect(await waitUntil { host.search.task == nil })
        #expect(host.search.matches.isEmpty)
    }

    @Test("regex match cap reports incomplete status")
    func regexMatchCapReportsIncomplete() {
        let host = makeHost()
        for idx in 0..<20 { host.print("tok \(idx)\r\n") }
        let outcome = PaneSearch.sweep(
            "tok", in: host.terminal.grid, caseSensitive: false, regex: true, maxMatches: 5)
        #expect(outcome.matches.count == 5)
        #expect(outcome.status == .incomplete)
    }

    @Test("older-lines scan interrupted by query change, bar close, or session switch discards late batch",
          arguments: ["replaceQuery", "closeBar", "switchSession"])
    func olderLinesScanInterruptedByChangeDiscardsLateBatch(_ change: String) async throws {
        let host = makeHost()
        defer { host.search.close() }
        host.print("OLD_HIT\r\n")
        for idx in 0..<25 { host.print("filler \(idx)\r\n") }

        host.search.show()
        host.search.regex = true
        host.search.regexTimeBudget = .seconds(5)
        let field = try #require(host.search.field)
        field.stringValue = "OLD_HIT"
        let resume = host.terminal.grid.documentRowRange.lowerBound + 5
        host.search.noteOlderSearch(
            .init(matches: [], status: .incomplete, resumeRow: resume),
            totalPushed: host.terminal.grid.scrollback.totalPushed)

        let entered = Mutex(false)
        let release = Mutex(false)
        defer { release.withLock { $0 = true } }
        host.search.sweepGate = {
            entered.withLock { $0 = true }
            while !release.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
        }
        host.search.searchOlderLines()
        let olderTask = try #require(host.search.task)
        #expect(await waitUntil { entered.withLock { $0 } })

        host.search.sweepGate = nil
        switch change {
        case "replaceQuery":
            field.stringValue = "ABSENT"
            host.search.updateResults(scrollsToMatch: false)
        case "closeBar":
            host.search.close()
        default:
            host.searchSessionID = UUID()
        }
        release.withLock { $0 = true }
        await olderTask.value
        #expect(await waitUntil { host.search.task == nil })
        #expect(host.search.matches.isEmpty)
        if change == "closeBar" { #expect(host.search.bar == nil) }
    }
}
