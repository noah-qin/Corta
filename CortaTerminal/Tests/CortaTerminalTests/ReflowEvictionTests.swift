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
import Synchronization
import Testing

@testable import CortaTerminal

@Suite("Bounded reflow")
struct ReflowEvictionTests {
    /// A ring large enough to retain every output row exercises the unpruned
    /// path. Rebuild it from the same input before each resize so earlier
    /// evictions cannot reappear when widening.
    private func unbounded(_ grid: Grid) -> Grid {
        var copy = grid
        let history = grid.scrollback
        copy.scrollback = Scrollback(limit: 1_000_000, alreadyPushed: history.totalPushed - history.count)
        for index in 0..<history.count { copy.scrollback.push(history[index]) }
        return copy
    }

    private func document(_ grid: Grid) -> [Line] {
        (-grid.scrollback.count..<grid.rows).map { grid.documentLine($0) }
    }

    private func compare(_ grid: Grid, rows: Int, columns: Int) -> Grid {
        let before = document(grid)
        var actual = grid
        var expected = unbounded(grid)
        actual.resize(rows: rows, columns: columns)
        expected.resize(rows: rows, columns: columns)
        #expect(actual.cursor == expected.cursor)
        #expect(actual.pendingWrap == expected.pendingWrap)
        #expect(actual.rowRemaps == expected.rowRemaps)
        #expect(actual.scrollback.totalPushed == expected.scrollback.totalPushed)
        let retained = min(grid.scrollback.limit, expected.scrollback.count)
        #expect(actual.scrollback.count == retained)
        #expect(document(actual) == Array(document(expected).suffix(retained + rows)))
        #expect(document(grid) == before)
        return actual
    }

    @Test("Eviction preserves styled lines, marks, matches and snapshots", arguments: [0, 1, 17, 257, 2_048])
    func mixedHistory(limit: Int) {
        var terminal = Terminal(rows: 6, columns: 32, scrollbackLimit: limit)
        for index in 0..<(limit + 31) {
            let line = "\u{1B}]133;A\u{7}\u{1B}[1;31m界e\u{301}👩‍💻\u{1B}[0m-\(index)-abcdefghijk\r\n"
            terminal.feed(Array(line.utf8))
        }
        terminal.feed(Array((String(repeating: "a", count: 26) + "needle").utf8))
        terminal.compressColdScrollback()
        let snapshot = terminal.grid
        #expect(snapshot.pendingWrap)
        let narrow = compare(snapshot, rows: 6, columns: 8)
        #expect(narrow.pendingWrap)
        let matches = Search.find("needle", in: narrow)
        #expect(matches == [SelectionRange(start: .init(row: 5, column: 2), end: .init(row: 5, column: 7))])
        for match in matches { #expect(Selection.text(of: match, in: narrow) == "needle") }
        let wide = compare(narrow, rows: 9, columns: 47)
        _ = compare(wide, rows: limit == 0 ? 9 : 3, columns: 1)
    }

    @Test("Compressed histories retain the same suffix on both sides of the pruning threshold",
          arguments: [9_999, 10_000, 10_001])
    func largeHistory(limit: Int) {
        var terminal = Terminal(rows: 6, columns: 32, scrollbackLimit: limit)
        for index in 0..<(limit + 20) {
            terminal.feed(Array("\u{1B}]133;A\u{7}\u{1B}[31m界e\u{301}🙂\u{1B}[0m-\(index)-abcdefghijk\r\n".utf8))
        }
        terminal.compressColdScrollback()
        #expect(terminal.grid.scrollback.count == limit)
        let narrow = compare(terminal.grid, rows: 4, columns: 8)
        _ = compare(narrow, rows: 8, columns: 5)
    }

    @Test("A long chain can straddle the screen or precede the cursor")
    func longChain() {
        var terminal = Terminal(rows: 8, columns: 80, scrollbackLimit: 512)
        terminal.feed(Array(String(repeating: "a界🙂", count: 7_000).utf8))
        let first = terminal.grid
        terminal.feed(Array("\r\nnext\r\ntrailing\u{1B}[1A".utf8))
        let second = terminal.grid
        let pane = compare(first, rows: 4, columns: 7)
        _ = compare(second, rows: 3, columns: 5)
        _ = compare(pane, rows: 17, columns: 132)
    }

    @Test("Independent sessions compress their rebuilt histories without changing old snapshots")
    func concurrentPanes() throws {
        var panes: [TerminalSession] = []
        defer { for pane in panes { pane.stop() } }
        var snapshots: [Grid] = []
        for (name, limit) in [("left", 2_048), ("right", Scrollback.defaultLimit + 1)] {
            let pane = try TerminalSession(
                executable: "/bin/cat", size: TerminalSize(rows: 6, columns: 32), scrollbackLimit: limit)
            panes.append(pane)
            let bytes = Array(String(repeating: "\(name) abcdefghijklmnop\r\n", count: limit + 52).utf8)
            pane.state.withLock {
                $0.terminal.feed(bytes)
                $0.terminal.compressColdScrollback()
            }
            pane.start()
            snapshots.append(pane.snapshot())
        }
        for pane in panes { pane.resize(to: TerminalSize(rows: 6, columns: 8)) }
        for (pane, snapshot) in zip(panes, snapshots) {
            let deadline = SuspendingClock.now + testTimeout(30)
            while SuspendingClock.now < deadline {
                if pane.state.withLock({ $0.terminal.grid.columns == 8 && !$0.terminal.hasCompressionWork }) { break }
                Thread.sleep(forTimeInterval: 0.001)
            }
            let rebuilt = pane.snapshot()
            #expect(rebuilt.columns == 8)
            #expect(rebuilt.scrollback.compressedBatchCount > 0)
            #expect(!pane.state.withLock { $0.terminal.hasCompressionWork })
            #expect(snapshot.columns == 32)
            let expected = compare(snapshot, rows: 6, columns: 8)
            #expect(document(rebuilt) == document(expected))
            #expect(rebuilt.scrollback.totalPushed == expected.scrollback.totalPushed)
        }
    }
}
