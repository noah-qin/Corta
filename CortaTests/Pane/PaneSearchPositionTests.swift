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

extension PaneSearchTests {
    @Test func barChecksWideCursorOnlyAtASlotEdge() {
        let host = SearchTestHost()
        host.print("中\r")
        let top = CGRect(x: 91, y: 34, width: 253, height: 54)
        let bottom = CGRect(x: 91, y: 429, width: 253, height: 54)
        func obstacle(_ cell: CGRect) -> CGRect {
            PaneSearch.cursorObstacle(cell, near: [top, bottom], snapshot: host.snapshot)
        }
        let away = CGRect(x: 82, y: 200, width: 8, height: 16)
        let inside = CGRect(x: 100, y: 67, width: 8, height: 16)
        #expect(obstacle(away) == away)
        #expect(obstacle(inside) == inside)
        #expect(host.snapshots == 0)

        let first = CGRect(x: 82, y: 67, width: 8, height: 16)
        let below = CGRect(x: 82, y: 440, width: 8, height: 16)
        #expect(obstacle(first).intersects(top))
        #expect(obstacle(below).intersects(bottom))
        host.print("\u{1B}[2G")
        let second = CGRect(x: 345, y: 67, width: 8, height: 16)
        #expect(obstacle(second).intersects(top))
        host.print("\rA\r")
        #expect(obstacle(first) == first)
        #expect(obstacle(below) == below)
    }

    @Test(arguments: [false, true])
    func barAvoidsTheLastGlyphOfAHistoryMatch(wide: Bool) async throws {
        let host = SearchTestHost()
        host.view.setFrameSize(NSSize(width: 354, height: 489))
        let terminal = TerminalView(frame: host.view.bounds)
        terminal.cellSize = NSSize(width: 8, height: 16)
        host.terminalView = terminal
        host.view.addSubview(terminal)
        host.terminal = Terminal(rows: 28, columns: 41, scrollbackLimit: 100)
        let query = wide ? "QA中" : "QAz"
        host.print("first\nnext\n旧命中 \(query)\n" + String(repeating: "log\n", count: 40))

        let search = host.search
        search.show()
        defer { search.close() }
        search.regex = false
        try #require(search.field).stringValue = query
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        host.view.layoutSubtreeIfNeeded()
        search.placeClearOfContent()
        host.view.layoutSubtreeIfNeeded()

        let hit = try #require(search.matchRect)
        let bar = try #require(search.bar)
        let frame = bar.convert(bar.bounds, to: terminal)
        #expect(host.scrollOffset > 0)
        #expect(hit.width == (wide ? 4 : 3) * terminal.cellSize.width)
        #expect(!frame.isEmpty && !frame.intersects(hit))
    }

    @Test(arguments: [false, true])
    func sameLineSearch(regex: Bool) async throws {
        let host = SearchTestHost()
        let search = host.search
        host.print(regex ? "中文error A error B error C\n" : "error A error B error C\n")
        search.show()
        defer { search.close() }
        search.regex = regex
        try #require(search.field).stringValue = regex ? "err.r" : "error"
        search.updateResults(scrollsToMatch: true)
        let initialSearch = try #require(search.task)
        await initialSearch.value
        try #require(search.task == nil)
        #expect(search.barModel.countText == "3/3")
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/3")
        #expect(search.matches[1].start.column == (regex ? 12 : 8))
        for lines in [1, 20] {
            host.print(String(repeating: "log\n", count: lines))
            host.scrollOffset = min(3, host.terminal.grid.scrollback.count)
            let offset = host.scrollOffset
            search.scheduleBackgroundRefresh()
            try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
            #expect(search.barModel.countText == "2/3")
            #expect(host.scrollOffset == offset)
        }
    }

    @Test func resizeAndRewriteKeepTheClosestStartingCell() async throws {
        let host = SearchTestHost()
        let search = host.search
        host.print("error A error B error C")
        search.show()
        defer { search.close() }
        search.regex = false
        try #require(search.field).stringValue = "error"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/3")

        host.terminal.resize(rows: 10, columns: 42)
        search.invalidateResults(preservingAnchor: true)
        #expect(search.highlights.isEmpty)
        await search.task?.value
        #expect(search.barModel.countText == "2/3")

        host.print("\r\u{1B}[2Kerror     error")
        search.scheduleBackgroundRefresh()
        try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
        #expect(search.barModel.countText == "2/2")
        #expect(search.currentMatchAnchor?.column == 10)
    }
}

extension PaneSearchTests {
    @Test func burstTakesOneLateSnapshotAndClearDoesNotNeedASession() async throws {
        let host = SearchTestHost()
        let search = host.search
        search.show()
        defer { search.close() }
        let field = try #require(search.field)
        let before = host.snapshots
        let scans = Mutex(0)
        search.sweepGate = { scans.withLock { $0 += 1 } }
        for query in ["e", "er", "err", "error"] {
            field.stringValue = query
            search.updateResults(scrollsToMatch: true)
        }
        host.print("error\n")
        search.scheduleBackgroundRefresh()
        #expect(host.snapshots == before)
        await search.task?.value
        #expect(search.highlights.count == 1)
        #expect(scans.withLock { $0 } == 1)
        #expect(host.snapshots == before + 2, "one sweep and one scroll")
        #expect(search.pacingWake == nil)
        #expect(!search.needsRefresh)

        // Clearing must cancel a paced refresh. The main actor may resume
        // this test after the real pacing interval has already elapsed.
        try #require(search.lastSweepLanded != nil)
        search.lastSweepLanded = .now
        search.scheduleBackgroundRefresh()
        try #require(search.pacingWake != nil)
        host.searchSessionID = nil
        field.stringValue = ""
        search.updateResults(scrollsToMatch: true)
        #expect(search.task == nil && search.pacingWake == nil)
        #expect(search.highlights.isEmpty && search.barModel.countText.isEmpty)
        #expect(host.snapshots == before + 2)
    }

    @Test func replacedSessionIsRejectedBeforeTakingTheGrid() async throws {
        let host = SearchTestHost()
        host.print("P04MARKER\n")
        let search = host.search
        search.show()
        defer { search.close() }
        let before = host.snapshots
        try #require(search.field).stringValue = "P04"
        search.updateResults(scrollsToMatch: true)
        host.searchSessionID = UUID()
        await search.task?.value
        #expect(host.snapshots == before)
        #expect(search.task == nil && search.matches.isEmpty)
    }

    @Test func closedQueryCannotLandAfterReopening() async throws {
        let host = SearchTestHost()
        host.print("P04MARKER\n")
        let search = host.search
        search.show()
        defer { search.close() }
        let gate = SearchSweepGate()
        defer { gate.release() }
        search.sweepGate = { gate.wait() }
        try #require(search.field).stringValue = "P04"
        search.updateResults(scrollsToMatch: true)
        let old = try #require(search.task)
        try #require(await waitUpTo(5) { gate.entered })
        search.close()
        search.show()
        search.sweepGate = nil
        try #require(search.field).stringValue = "MARKER"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        gate.release()
        await old.value
        #expect(old.isCancelled)
        #expect(search.matches.first?.start.column == 3)
    }

    @Test func recentOutputRegexAndLongHistoryKeepTheLongDelay() {
        let host = SearchTestHost()
        let search = host.search
        #expect(search.queryDelay == .milliseconds(40))
        search.regex = true
        #expect(search.queryDelay == .milliseconds(150))
        search.regex = false
        search.lastOutput = .now
        #expect(search.queryDelay == .milliseconds(150))
        search.lastOutput = nil
        host.terminal = Terminal(rows: 2, columns: 8, scrollbackLimit: 12_000)
        host.print(String(repeating: "x\n", count: 10_010))
        #expect(search.queryDelay == .milliseconds(150))
    }

    @Test func typingDuringOutputIncludesEarlyBatchesAndPacesTheRest() async throws {
        let host = SearchTestHost()
        let search = host.search
        search.show()
        defer { search.close() }
        let gate = SearchSweepGate()
        defer { gate.release() }
        search.sweepGate = { gate.wait() }
        try #require(search.field).stringValue = "hit"
        search.updateResults(scrollsToMatch: true)
        host.print("hit\n")
        search.scheduleBackgroundRefresh()
        try #require(await waitUpTo(5) { gate.entered })
        #expect(!search.needsRefresh)
        for _ in 0..<20 {
            host.print("hit\n")
            search.scheduleBackgroundRefresh()
        }
        #expect(search.needsRefresh)
        let generation = search.generation
        gate.release()
        await search.task?.value
        #expect(search.barModel.countText == "1/1")
        #expect(search.pacingWake != nil)
        host.scrollOffset = 4
        try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
        #expect(search.barModel.countText == "1/21")
        #expect(search.generation == generation + 1)
        #expect(host.scrollOffset == 4)
    }
}

extension PaneSearchTests {
    @Test func evictionPrefersTheClosestColumnOnTheFirstSurvivingRow() async throws {
        let host = SearchTestHost()
        host.terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 2)
        host.print("hit     hit\nhit     hit\n")
        let search = host.search
        search.show()
        defer { search.close() }
        try #require(search.field).stringValue = "hit"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        search.showPreviousMatch()
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/4")

        // Three rows pushed into a two-row history evicts only the first.
        host.print("log\nlog\nlog\nlog\n")
        try #require(host.terminal.grid.scrollback.totalPushed == 3)
        search.scheduleBackgroundRefresh()
        try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
        #expect(search.barModel.countText == "2/2")
        #expect(search.currentMatchAnchor == SelectionPoint(row: 1, column: 8))
    }

    @Test func firstHitFromOutputLeavesTheViewportAlone() async throws {
        let host = SearchTestHost()
        host.print(String(repeating: "log\n", count: 18))
        let search = host.search
        search.show()
        defer { search.close() }
        try #require(search.field).stringValue = "hit"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        try #require(search.matches.isEmpty)
        host.scrollOffset = 5
        host.print("hit hit")
        search.scheduleBackgroundRefresh()
        try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
        #expect(search.barModel.countText == "2/2")
        #expect(host.scrollOffset == 5)
    }
}

/// Park the background scan after the main actor has taken its snapshot.
private final class SearchSweepGate: Sendable {
    private let started = Mutex(false)
    private let released = Mutex(false)

    var entered: Bool { started.withLock { $0 } }

    func wait() {
        started.withLock { $0 = true }
        while !released.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.002) }
    }

    func release() {
        released.withLock { $0 = true }
    }
}

extension PaneSearchTests {
    @Test(arguments: [false, true])
    func repeatedMatchSurvivesSoftWrapAndWidening(regex: Bool) async throws {
        let host = SearchTestHost()
        host.terminal = Terminal(rows: 10, columns: 60)
        host.print("中文error A error B error C")
        let search = host.search
        search.show()
        defer { search.close() }
        search.regex = regex
        try #require(search.field).stringValue = regex ? "err.r" : "error"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/3")
        for width in [8, 15, 60] {
            host.terminal.resize(rows: 10, columns: width)
            search.invalidateResults(preservingAnchor: true)
            await search.task?.value
            #expect(search.barModel.countText == "2/3")
            let index = try #require(search.currentMatchIndex)
            #expect(search.matches[index].start == SelectionPoint(row: 12 / width, column: 12 % width))
        }
    }
}
