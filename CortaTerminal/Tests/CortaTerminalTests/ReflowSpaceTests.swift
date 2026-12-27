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

import Testing

@testable import CortaTerminal

@Suite("Spaces at a soft wrap")
struct ReflowSpaceTests {
    @Test(arguments: ["abc def", "ab  cde", "    abc", "ab 界x", "abc 界x", "界a bcd", "abc 🫧x"])
    func historyKeepsSpacesBeforeTheContinuation(_ text: String) {
        var terminal = Terminal(rows: 2, columns: 8, scrollbackLimit: 20)
        terminal.feed(Array((text + "\r\nx\r\ny").utf8))
        for width in [4, 8] {
            terminal.resize(rows: 2, columns: width)
            #expect(terminal.grid.logicalLines().map(\.text) == [text, "x", "y"])
            let matches = Search.find(text, in: terminal.grid)
            #expect(matches.map { Selection.text(of: $0, in: terminal.grid) } == [text])
        }
    }

    @Test(arguments: ["abc def", "abc defg", "ab 界x", "abc 界x"])
    func historyAndScreenKeepTheCursorAndPendingWrap(_ text: String) {
        var terminal = Terminal(rows: 1, columns: 8, scrollbackLimit: 20)
        terminal.feed(Array(text.utf8))
        let before = terminal.grid
        terminal.resize(rows: 1, columns: 4)
        #expect(terminal.grid.scrollback.count == 1)
        #expect(terminal.grid.logicalLines().map(\.text) == [text])
        terminal.resize(rows: 1, columns: 8)
        #expect(terminal.grid.cursor == before.cursor)
        #expect(terminal.grid.pendingWrap == before.pendingWrap)
        #expect(terminal.grid.line(0) == before.line(0))
    }

    @Test(arguments: ["界", "🫧", "✈️"], ["", "\u{1B}[41m"])
    func wideMarginIsDistinctFromATypedSpace(_ wide: String, _ style: String) {
        for prefix in ["abc", "abc ", "ab "] {
            let text = prefix + wide + "x"
            var terminal = Terminal(rows: 2, columns: 4, scrollbackLimit: 20)
            terminal.feed(Array((style + text + "\u{1B}[0m").utf8))
            #expect(terminal.grid.logicalLines().map(\.text) == [text])
            #expect((terminal.grid[0, 3].background == .default) == style.isEmpty)
            terminal.feed(Array("\r\nx\r\ny".utf8))
            let matches = Search.find(text, in: terminal.grid)
            #expect(matches.map { Selection.text(of: $0, in: terminal.grid) } == [text])
            #expect((terminal.grid.scrollback[0][3].background == .default) == style.isEmpty)
            terminal.resize(rows: 2, columns: 8)
            #expect(terminal.grid.logicalLines().map(\.text) == [text, "x", "y"])
        }
    }

    @Test func compressedHistorySearchKeepsRealWordBoundaries() {
        var terminal = Terminal(rows: 2, columns: 8, scrollbackLimit: 4_096)
        let lines = 1_024
        terminal.feed(Array(String(repeating: "abc def\r\n", count: lines).utf8))
        terminal.resize(rows: 2, columns: 4)
        terminal.compressColdScrollback()
        #expect(terminal.grid.scrollback.compressedBatchCount > 0)
        #expect(Search.find("abc def", in: terminal.grid).count == lines)
        #expect(Search.find("abcdef", in: terminal.grid).isEmpty)
        terminal.resize(rows: 2, columns: 8)
        #expect(Search.find("abc def", in: terminal.grid).count == lines)
    }

    @Test func erasedContinuationCannotEvictAnEarlierHistoryRow() {
        var terminal = Terminal(rows: 2, columns: 16, scrollbackLimit: 3)
        let spaces = String(repeating: " ", count: 15)
        terminal.feed(Array(("ok\r\n" + spaces + "\u{1B}[41m界\u{1B}[0m\u{1B}[2K\r\nx\r\ny").utf8))
        #expect(terminal.grid.scrollback.count == 3)
        terminal.resize(rows: 2, columns: 2)
        #expect(terminal.grid.logicalLines().map(\.text) == ["ok", "", "x", "y"])
    }

    @Test func wrappedSpacesFitInTheExistingRowSpan() {
        #expect(MemoryLayout<Line>.stride == 16)
        #expect(MemoryLayout<Scrollback.RowSpan>.stride == 12)
        var history = Scrollback(limit: 3)
        var line = Line(wrapped: true)
        line[79] = .blank
        history.push(line)
        #expect(history.batches.first?.arena.isEmpty == true)
        #expect(history[0] == line)
        line.wrapped = false
        history.push(line)
        #expect(history[1].isEmpty)
        line.wrapped = true
        line[Int(UInt16.max)] = .blank
        history.push(line)
        #expect(history[2] == line)
    }
}
