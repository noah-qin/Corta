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

/// The grid API, driven directly. No parser, no escape sequences.
@Suite("Grid")
struct GridTests {
    @Test("bidi overrides and hidden zero-width characters draw as U+FFFD, joiners stay invisible")
    func concealingScalarsAreVisible() {
        var grid = Grid(rows: 2, columns: 20)
        for scalar in "l\u{202E}s\u{200B}x\u{2066}y\u{FEFF}z".unicodeScalars { grid.write(scalar.value) }
        // Each concealing scalar takes a cell of its own, so the eye sees it.
        #expect(grid.cursor.column == 9)
        #expect(grid.lines[0][1].scalar == 0xFFFD)
        #expect(grid.lines[0][3].scalar == 0xFFFD)

        var joined = Grid(rows: 2, columns: 20)
        for scalar in "a\u{200D}b\u{200C}c\u{200E}d".unicodeScalars { joined.write(scalar.value) }
        #expect(joined.cursor.column == 4, "ZWJ, ZWNJ and LRM are real text and stay zero-width")
    }

    @Test("tag characters are visible except inside a subdivision flag, which stays bounded")
    func tagCharactersOutsideAFlagAreVisible() {
        let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        var flag = Grid(rows: 2, columns: 20)
        for scalar in scotland.unicodeScalars { flag.write(scalar.value) }
        #expect(flag.cursor.column == 2, "a subdivision flag is one wide cluster")

        var smuggled = Grid(rows: 2, columns: 20)
        for scalar in "a\u{E0068}\u{E0069}".unicodeScalars { smuggled.write(scalar.value) }
        #expect(smuggled.cursor.column == 3, "tags after a letter each show as U+FFFD")

        var stuffed = Grid(rows: 2, columns: 40)
        for scalar in (scotland + "\u{E0068}").unicodeScalars { stuffed.write(scalar.value) }
        #expect(stuffed.cursor.column == 3, "nothing hides after the cancel tag")

        var others = Grid(rows: 2, columns: 20)
        for scalar in "a\u{206A}b\u{180E}c".unicodeScalars { others.write(scalar.value) }
        #expect(others.cursor.column == 5)
    }

    @Test("an ASCII run matches scalar writes across wraps")
    func asciiRunMatchesScalarWrites() {
        let bytes = Array("abcdefghij".utf8)
        var batched = Grid(rows: 3, columns: 4)
        var scalar = Grid(rows: 3, columns: 4)

        batched.writeASCII(bytes[...])
        for byte in bytes { scalar.write(UInt32(byte)) }

        #expect(batched.dump() == scalar.dump())
        #expect(batched.cursor == scalar.cursor)
        #expect(batched.pendingWrap == scalar.pendingWrap)
        #expect(batched.scrollback.lines == scalar.scrollback.lines)
    }

    @Test("the ASCII run fast path does not print DEL")
    func asciiRunDoesNotPrintDEL() {
        var terminal = Terminal(rows: 2, columns: 8)
        terminal.feed([0x61, 0x7F, 0x62])
        #expect(terminal.grid[0, 0].scalar == 0x61)
        #expect(terminal.grid[0, 1].scalar == 0x62)
        #expect(terminal.grid.cursor.column == 2)
    }

    @Test("an ASCII run repairs wide pairs at both boundaries")
    func asciiRunRepairsWideBoundaries() {
        var grid = Grid(rows: 1, columns: 8)
        grid.moveCursor(row: 0, column: 1)
        grid.write(0x754C)
        grid.moveCursor(row: 0, column: 4)
        grid.write(0x754C)

        grid.moveCursor(row: 0, column: 2)
        grid.writeASCII(Array("xyz".utf8)[...])

        #expect(grid[0, 1].isBlank)
        #expect(grid[0, 2].scalar == UInt32(UnicodeScalar("x").value))
        #expect(grid[0, 3].scalar == UInt32(UnicodeScalar("y").value))
        #expect(grid[0, 4].scalar == UInt32(UnicodeScalar("z").value))
        #expect(grid[0, 5].isBlank)
    }

    @Test("programmable tab stops support forward backward and clearing")
    func programmableTabStops() {
        var grid = Grid(rows: 2, columns: 32)
        grid.tabForward(2)
        #expect(grid.cursor.column == 16)
        grid.tabBackward(1)
        #expect(grid.cursor.column == 8)
        grid.clearTabStop(atCursorOnly: true)
        grid.moveCursor(row: 0, column: 0)
        grid.tab()
        #expect(grid.cursor.column == 16)
        grid.clearTabStop(atCursorOnly: false)
        grid.moveCursor(row: 0, column: 20)
        grid.setTabStop()
        grid.moveCursor(row: 0, column: 0)
        grid.tab()
        #expect(grid.cursor.column == 20)
    }

    @Test("IND NEL and RI dispatch through their seven-bit escape forms")
    func indexEscapeForms() {
        var terminal = Terminal(rows: 6, columns: 10)
        terminal.feed(Array("\u{1B}[3;5H\u{1B}M".utf8))
        #expect(terminal.grid.cursor == Cursor(row: 1, column: 4))
        terminal.feed(Array("\u{1B}D".utf8))
        #expect(terminal.grid.cursor == Cursor(row: 2, column: 4))
        terminal.feed(Array("\u{1B}E".utf8))
        #expect(terminal.grid.cursor == Cursor(row: 3, column: 0))
    }

    @Test("RIS restores initial screen cursor margins and modes")
    func risResetsTerminalState() {
        var terminal = Terminal(rows: 6, columns: 10)
        terminal.feed(Array("text\u{1B}[?1004h\u{1B}[2;4r\u{1B}[5;5H\u{1B}c".utf8))
        #expect(terminal.grid.cursor == Cursor())
        #expect(terminal.grid.marginTop == 0)
        #expect(terminal.grid.marginBottom == 5)
        #expect(terminal.grid.line(0).isEmpty)
        #expect(!terminal.isFocusReportingEnabled)
    }

    @Test("vertical cursor movement clamps to active margins")
    func verticalMovementClampsToMargins() {
        var grid = Grid(rows: 8, columns: 10)
        grid.setScrollRegion(top: 2, bottom: 5)
        grid.moveCursor(row: 3, column: 4)
        grid.moveCursorUp(99)
        #expect(grid.cursor == Cursor(row: 2, column: 4))
        grid.moveCursorDown(99)
        #expect(grid.cursor == Cursor(row: 5, column: 4))
    }

    /// Writes `text` as ASCII. The parser does not exist yet at this step.
    private func write(_ text: String, to grid: inout Grid) {
        for scalar in text.unicodeScalars { grid.write(scalar.value) }
    }

    @Test("a new grid is blank with the cursor at the origin")
    func newGridIsBlank() {
        let grid = Grid(rows: 4, columns: 10)
        #expect(grid.rows == 4)
        #expect(grid.columns == 10)
        #expect(grid.cursor == Cursor(row: 0, column: 0))
        #expect(grid[0, 0] == .blank)
        #expect(grid[3, 9] == .blank)
    }

    @Test("dimensions are clamped to something a screen could be")
    func dimensionsAreClamped() {
        #expect(Grid(rows: 0, columns: 0).rows == 1)
        #expect(Grid(rows: 0, columns: 0).columns == 1)
        #expect(Grid(rows: 1_000_000, columns: 1_000_000).rows == Grid.maxRows)
        #expect(Grid(rows: 1_000_000, columns: 1_000_000).columns == Grid.maxColumns)
    }

    @Test("writing advances the cursor and stores the pen")
    func writingStoresThePen() {
        var grid = Grid(rows: 4, columns: 10)
        grid.pen.foreground = .indexed(3)
        grid.pen.attributes = .bold
        write("hi", to: &grid)

        #expect(grid.cursor == Cursor(row: 0, column: 2))
        #expect(grid[0, 0].scalar == 0x68)
        #expect(grid[0, 0].foreground == .indexed(3))
        #expect(grid[0, 0].attributes == .bold)
        #expect(grid[0, 1].scalar == 0x69)
        #expect(grid[0, 2] == .blank)
    }

    // MARK: - Deferred wrap

    /// DEC STD 070 and every xterm-compatible terminal: a character printed
    /// into the last column leaves the cursor on that column with wrap
    /// pending. It is the *next* printable character that wraps.
    @Test("the cursor stays in the last column until the next character")
    func wrapIsDeferred() {
        var grid = Grid(rows: 4, columns: 4)
        write("abcd", to: &grid)

        #expect(grid.cursor == Cursor(row: 0, column: 3))
        #expect(grid.pendingWrap)
        #expect(!grid.line(0).wrapped)

        write("e", to: &grid)
        #expect(grid.cursor == Cursor(row: 1, column: 1))
        #expect(grid.line(0).wrapped)
        #expect(grid[1, 0].scalar == 0x65)
    }

    /// The wrap flag is what tells reflow, selection and search that two
    /// rows are one logical line (`DECISIONS.md` D03). A newline must not set
    /// it, or copying two separate commands would join them.
    @Test("an explicit line feed does not set the wrap flag")
    func lineFeedDoesNotWrap() {
        var grid = Grid(rows: 4, columns: 4)
        write("ab", to: &grid)
        grid.lineFeed()
        grid.carriageReturn()
        write("cd", to: &grid)

        #expect(!grid.line(0).wrapped)
        #expect(grid.cursor == Cursor(row: 1, column: 2))
    }

    @Test("moving the cursor disarms a pending wrap")
    func cursorMovementDisarmsPendingWrap() {
        var grid = Grid(rows: 4, columns: 4)
        write("abcd", to: &grid)
        #expect(grid.pendingWrap)
        grid.moveCursorLeft(1)
        #expect(!grid.pendingWrap)
        #expect(grid.cursor == Cursor(row: 0, column: 2))
    }

    @Test("backspace out of a pending wrap disarms instead of moving")
    func backspaceDisarmsPendingWrap() {
        var grid = Grid(rows: 4, columns: 4)
        write("abcd", to: &grid)
        grid.backspace()
        #expect(!grid.pendingWrap)
        #expect(grid.cursor == Cursor(row: 0, column: 3))

        grid.backspace()
        #expect(grid.cursor == Cursor(row: 0, column: 2))
    }

    @Test("backspace stops at the left margin")
    func backspaceStopsAtTheMargin() {
        var grid = Grid(rows: 4, columns: 4)
        grid.backspace()
        #expect(grid.cursor == Cursor(row: 0, column: 0))
    }
}

extension GridTests {
    // MARK: - Movement

    @Test("cursor movement is clamped to the screen")
    func movementIsClamped() {
        var grid = Grid(rows: 4, columns: 10)
        grid.moveCursor(row: 2, column: 5)
        #expect(grid.cursor == Cursor(row: 2, column: 5))

        grid.moveCursorUp(100)
        #expect(grid.cursor == Cursor(row: 0, column: 5))
        grid.moveCursorDown(100)
        #expect(grid.cursor == Cursor(row: 3, column: 5))
        grid.moveCursorRight(100)
        #expect(grid.cursor == Cursor(row: 3, column: 9))
        grid.moveCursorLeft(100)
        #expect(grid.cursor == Cursor(row: 3, column: 0))
        grid.moveCursor(row: -5, column: -5)
        #expect(grid.cursor == Cursor(row: 0, column: 0))
    }

    /// VT100 User Guide: default tab stops are every eight columns.
    @Test("tab lands on every eighth column and stops at the margin")
    func tabStopsAreEveryEight() {
        var grid = Grid(rows: 2, columns: 20)
        grid.tab()
        #expect(grid.cursor.column == 8)
        grid.tab()
        #expect(grid.cursor.column == 16)
        grid.tab()
        #expect(grid.cursor.column == 19)
    }

    @Test("a line feed on the last row scrolls instead of moving")
    func lineFeedScrollsAtTheBottom() {
        var grid = Grid(rows: 3, columns: 10)
        write("one", to: &grid)
        grid.lineFeed()
        grid.carriageReturn()
        write("two", to: &grid)
        grid.lineFeed()
        grid.carriageReturn()
        write("three", to: &grid)
        #expect(grid.cursor == Cursor(row: 2, column: 5))

        grid.lineFeed()
        #expect(grid.cursor == Cursor(row: 2, column: 5))
        #expect(grid[0, 0].scalar == 0x74)  // "two"
        #expect(grid[1, 0].scalar == 0x74)  // "three"
        #expect(grid.line(2).isEmpty)
    }

    @Test("scrolling by more than the screen height clears it")
    func scrollingPastTheScreenClearsIt() {
        var grid = Grid(rows: 3, columns: 10)
        write("one", to: &grid)
        grid.scrollUp(99)
        #expect(grid.rows == 3)
        for row in 0..<3 { #expect(grid.line(row).isEmpty) }
    }

    // MARK: - Erasing

    @Test("erase to end of line clears the cursor cell and the tail")
    func eraseToEndOfLine() {
        var grid = Grid(rows: 2, columns: 10)
        write("abcdef", to: &grid)
        grid.moveCursor(row: 0, column: 3)
        grid.eraseLine(.toEnd)

        #expect(grid[0, 2].scalar == 0x63)
        #expect(grid[0, 3] == .blank)
        #expect(grid[0, 5] == .blank)
        #expect(grid.line(0).count == 3)
    }

    @Test("erase to start of line includes the cursor cell")
    func eraseToStartOfLine() {
        var grid = Grid(rows: 2, columns: 10)
        write("abcdef", to: &grid)
        grid.moveCursor(row: 0, column: 3)
        grid.eraseLine(.toStart)

        #expect(grid[0, 3] == .blank)
        #expect(grid[0, 4].scalar == 0x65)
    }

    /// Background colour erase, as in xterm: erased cells take the current
    /// background but no foreground or attributes.
    @Test("erasing under a background colour paints it")
    func erasingPaintsTheBackground() {
        var grid = Grid(rows: 2, columns: 6)
        grid.pen.background = .indexed(4)
        grid.pen.foreground = .indexed(1)
        grid.pen.attributes = .underline
        grid.eraseLine(.all)

        #expect(grid[0, 5].background == .indexed(4))
        #expect(grid[0, 5].foreground == .default)
        #expect(grid[0, 5].attributes.isEmpty)
        #expect(grid.line(0).count == 6)
    }

    @Test("erase display to end clears the rest of the screen")
    func eraseDisplayToEnd() {
        var grid = Grid(rows: 3, columns: 6)
        for row in 0..<3 {
            grid.moveCursor(row: row, column: 0)
            write("abcdef", to: &grid)
        }
        grid.moveCursor(row: 1, column: 2)
        grid.eraseDisplay(.toEnd)

        #expect(grid[0, 5].scalar == 0x66)
        #expect(grid[1, 1].scalar == 0x62)
        #expect(grid[1, 2] == .blank)
        #expect(grid.line(2).isEmpty)
    }

    @Test("erase display to start clears everything above and left")
    func eraseDisplayToStart() {
        var grid = Grid(rows: 3, columns: 6)
        for row in 0..<3 {
            grid.moveCursor(row: row, column: 0)
            write("abcdef", to: &grid)
        }
        grid.moveCursor(row: 1, column: 2)
        grid.eraseDisplay(.toStart)

        #expect(grid.line(0).isEmpty)
        #expect(grid[1, 2] == .blank)
        #expect(grid[1, 3].scalar == 0x64)
        #expect(grid[2, 0].scalar == 0x61)
    }

    @Test("erase display all clears the screen and leaves the cursor")
    func eraseDisplayAll() {
        var grid = Grid(rows: 3, columns: 6)
        for row in 0..<3 {
            grid.moveCursor(row: row, column: 0)
            write("abcdef", to: &grid)
        }
        grid.moveCursor(row: 1, column: 2)
        grid.eraseDisplay(.all)

        for row in 0..<3 { #expect(grid.line(row).isEmpty) }
        #expect(grid.cursor == Cursor(row: 1, column: 2))
    }

    @Test func colouredFullEraseKeepsSnapshotAndSharesFreshRows() {
        var grid = Grid(rows: 120, columns: 400)
        write("hello", to: &grid)
        let prior = grid
        grid.pen.background = .indexed(4)
        grid.eraseDisplay(.all)

        #expect(grid.cursor == prior.cursor)
        #expect(prior[0, 0].scalar == 0x68)
        #expect(grid[0, 0].scalar == 0x20)
        #expect(grid[119, 399].background == .indexed(4))
        #expect(grid.line(0) == grid.line(119))
        write("x", to: &grid)
        #expect(grid[0, 5].scalar == 0x78)
        #expect(grid[119, 5].scalar == 0x20)
    }

    /// Erasing to the end of a row means it no longer continues onto the
    /// next one.
    @Test("erasing the tail of a row clears its wrap flag")
    func erasingClearsTheWrapFlag() {
        var grid = Grid(rows: 3, columns: 4)
        write("abcde", to: &grid)
        #expect(grid.line(0).wrapped)

        grid.moveCursor(row: 0, column: 2)
        grid.eraseLine(.toEnd)
        #expect(!grid.line(0).wrapped)
    }

    /// Shrinking must not `removeLast`, which throws away the rows the
    /// cursor and the newest output are on — silently, since they never
    /// reach the scrollback either. Making a window smaller would eat the
    /// last commands you had run.
    @Test func shrinkingRowsScrollsIntoScrollbackInsteadOfTruncating() {
        var grid = Grid(rows: 5, columns: 10, scrollbackLimit: 100)
        for line in 1...5 {
            grid.write(UInt32(48 + line))   // "1" ... "5"
            if line < 5 { grid.lineFeed() }
        }
        #expect(grid.cursor.row == 4)

        grid.resize(rows: 3, columns: 10)

        // The newest row survives and the cursor is still on it.
        #expect(grid.rows == 3)
        #expect(grid.cursor.row == 2)
        // `lineFeed` moves down without returning to column 0, so row n
        // holds its digit at column n.
        #expect(grid.line(2)[4].scalar == 53)   // "5", from old row 4
        // The rows that came off the top went to history, not to nothing.
        #expect(grid.scrollback.count == 2)
        #expect(grid.scrollback[0][0].scalar == 49)   // "1", old row 0
        #expect(grid.scrollback[1][1].scalar == 50)   // "2", old row 1
    }

    @Test("DECSTR resets margins and saved cursor without moving or erasing")
    func softReset() {
        var terminal = Terminal(rows: 6, columns: 8)
        terminal.feed(Array("kept".utf8))
        terminal.feed(Array("\u{1B}[2;4r\u{1B}[5;6H\u{1B}7\u{1B}[!p".utf8))

        #expect(terminal.grid.cursor == Cursor(row: 4, column: 5))
        #expect(terminal.grid.marginTop == 0)
        #expect(terminal.grid.marginBottom == 5)
        #expect(terminal.grid[0, 0].scalar == 0x6B)

        terminal.feed(Array("\u{1B}8".utf8))
        #expect(terminal.grid.cursor == Cursor())
    }
}
