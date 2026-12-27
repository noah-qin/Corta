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

/// Reflow: re-wrapping the document when the column count changes.
@Suite("Reflow")
struct ReflowTests {
    private func write(_ text: String, to grid: inout Grid) {
        for scalar in text.unicodeScalars { grid.write(scalar.value) }
    }

    private func joinedText(of grid: Grid) -> [String] {
        grid.logicalLines().map(\.text)
    }

    /// The scenario the roadmap names by hand: a line that wraps, scrolls
    /// into history, and is then re-wrapped by a resize. Golden in spirit —
    /// every value here is derived by hand from the input, not copied from
    /// a run of the code under test.
    ///
    /// Setup: "abcdefgh" wraps at 6 columns into "abcdef" (wrapped) + "gh",
    /// then two more lines push "abcdef" into scrollback (the row above it
    /// stays "gh", not itself wrapped — nothing continues past it, `\r\n`
    /// wrote the next line). Narrowing to 3 columns must re-wrap the whole
    /// eight-character logical line — "abcdefgh" — as "abc"/"def"/"gh",
    /// two of which land in scrollback and one on screen, and must not
    /// disturb "X" or "Y".
    @Test("narrowing re-wraps a line that already scrolled into history")
    func narrowingRewrapsAcrossTheScrollbackBoundary() {
        var grid = Grid(rows: 3, columns: 6, scrollbackLimit: 10)
        write("abcdefgh", to: &grid)
        grid.carriageReturn()
        grid.lineFeed()
        write("X", to: &grid)
        grid.carriageReturn()
        grid.lineFeed()
        write("Y", to: &grid)

        // Before resizing: "abcdef" already scrolled into history.
        #expect(grid.scrollback.count == 1)
        #expect(grid.scrollback[0].wrapped)

        grid.resize(rows: 3, columns: 3)

        #expect(grid.columns == 3)
        #expect(grid.scrollback.count == 2)
        #expect(grid.scrollback[0].wrapped)
        #expect(grid.scrollback[1].wrapped)
        #expect(joinedText(of: grid) == ["abcdefgh", "X", "Y"])

        // The cursor kept its logical position — right after "Y", the last
        // character typed — not its old (row, column).
        #expect(grid.cursor.row == 2)
        #expect(grid.cursor.column == 1)
        #expect(grid.line(2)[0].scalar == UInt32(UnicodeScalar("Y").value))
    }

    @Test("widening restores the original wrapping where it can")
    func wideningRestoresOriginalWrapping() {
        var grid = Grid(rows: 3, columns: 6, scrollbackLimit: 10)
        write("abcdefgh", to: &grid)

        grid.resize(rows: 3, columns: 3)
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == ["abcdefgh"])
        grid.resize(rows: 3, columns: 6)

        // Back at the original width, the same logical text wraps the same
        // way it originally did: "abcdef" (wrapped) then "gh".
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == ["abcdefgh"])
        var found = false
        for index in grid.documentRowRange {
            let line = grid.logicalLine(containing: index)
            if line.text == "abcdefgh" {
                #expect(line.firstRow <= 0)
                found = true
                break
            }
        }
        #expect(found)
    }

    @Test("narrowing preserves scrollback content across many rows")
    func narrowingPreservesFullScrollbackContent() {
        var grid = Grid(rows: 4, columns: 10, scrollbackLimit: 1_000)
        for line in 0..<50 {
            write("line-\(line)-0123456789", to: &grid)
            grid.carriageReturn()
            grid.lineFeed()
        }
        let before = joinedText(of: grid).filter { !$0.isEmpty }

        grid.resize(rows: 4, columns: 7)
        let after = joinedText(of: grid).filter { !$0.isEmpty }

        #expect(before == after)
    }

    @Test("a wide character pair is never split across a re-wrapped row")
    func widePairSurvivesRewrap() {
        var grid = Grid(rows: 3, columns: 6, scrollbackLimit: 10)
        write("aa中x", to: &grid)  // 'a','a' (2), '中' (2 wide), 'x' (1) = 5 cols of 6

        grid.resize(rows: 3, columns: 3)

        // At 3 columns, "aa中x" (2 + 2 + 1 = 5 display cells) cannot fit
        // "aa" and "中" on the same 3-wide row (中 needs 2, only 1 free) —
        // it must wrap whole onto the next row, never split.
        #expect(joinedText(of: grid).joined() == "aa中x")
        // No row anywhere holds a lone half of the pair: every row's raw
        // cell count that includes the wide lead also includes its spacer.
        for index in 0..<grid.rows {
            let line = grid.line(index)
            for column in 0..<line.count where line[column].attributes.contains(.wide) {
                #expect(column + 1 < line.count || column + 1 == grid.columns)
                if column + 1 < line.count {
                    #expect(line[column + 1].attributes.contains(.wideSpacer))
                }
            }
        }
    }

    @Test("the alternate screen resizes without reflowing")
    func alternateScreenIsNotReflowed() {
        var grid = Grid(rows: 3, columns: 10, scrollbackLimit: 10)
        write("hello", to: &grid)
        grid.enterAlternateScreen()
        write("wrapped-content-here", to: &grid)
        let beforeWrapped = grid.line(0).wrapped

        grid.resize(rows: 3, columns: 5)

        // Resizing truncated/padded, exactly as before reflow existed — it
        // did not re-wrap the alternate screen's content.
        #expect(grid.columns == 5)
        #expect(grid.line(0).wrapped == beforeWrapped)
    }

    // MARK: - The cursor past the last character

    /// A row keeps only up to its last written cell and a reflow trims
    /// trailing blanks, so a cursor resting after a typed space — a prompt's
    /// "> " — used to come back one column short.
    @Test("a cursor after a trailing space keeps its column")
    func cursorAfterTrailingSpaceKeepsItsColumn() {
        var grid = Grid(rows: 3, columns: 20)
        write("> ", to: &grid)
        grid.resize(rows: 3, columns: 30)
        #expect(grid.cursor == Cursor(row: 0, column: 2))
        write("x", to: &grid)
        #expect(grid[0, 2].scalar == UInt32(UnicodeScalar("x").value))
    }

    @Test("a cursor moved past a row's cells keeps its column")
    func cursorPastStoredCellsKeepsItsColumn() {
        var grid = Grid(rows: 3, columns: 20)
        write("ab", to: &grid)
        grid.moveCursor(row: 0, column: 12)
        grid.resize(rows: 3, columns: 30)
        #expect(grid.cursor == Cursor(row: 0, column: 12))

        // On a row with nothing on it at all.
        grid.moveCursor(row: 2, column: 7)
        grid.resize(rows: 3, columns: 25)
        #expect(grid.cursor == Cursor(row: 2, column: 7))
    }

    @Test("a cursor past the new margin stops at it")
    func cursorPastTheNewMarginIsClamped() {
        var grid = Grid(rows: 3, columns: 20)
        write("ab", to: &grid)
        grid.moveCursor(row: 0, column: 15)
        grid.resize(rows: 3, columns: 10)
        #expect(grid.cursor == Cursor(row: 0, column: 9))
    }

    /// Before, the cursor stayed on the last character it had written, and
    /// the next character overwrote it.
    @Test("a pending wrap widened becomes the column after the line")
    func pendingWrapWidenedMovesPastTheLastCharacter() {
        var grid = Grid(rows: 3, columns: 6)
        write("abcdef", to: &grid)
        #expect(grid.pendingWrap)
        grid.resize(rows: 3, columns: 10)
        #expect(grid.cursor == Cursor(row: 0, column: 6))
        #expect(!grid.pendingWrap)
        write("g", to: &grid)
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == ["abcdefg"])
    }

    @Test("a line that ends at the new margin leaves the wrap pending")
    func lineEndingAtTheNewMarginKeepsTheWrapPending() {
        var grid = Grid(rows: 4, columns: 10)
        write("abcdef", to: &grid)
        grid.resize(rows: 4, columns: 3)
        #expect(grid.cursor == Cursor(row: 1, column: 2))
        #expect(grid.pendingWrap)
        write("g", to: &grid)
        #expect(grid.cursor == Cursor(row: 2, column: 1))
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == ["abcdefg"])
    }

    // MARK: - Row shrink

    @Test("shrinking with blank rows below a prompt keeps input on the same line", arguments: [80, 72])
    func rowShrinkKeepsPromptVisible(columns: Int) {
        var grid = Grid(rows: 20, columns: 80)
        write("prompt> ", to: &grid)

        grid.resize(rows: 10, columns: columns)
        write("x", to: &grid)

        #expect(grid.scrollback.count == 0)
        #expect(grid.logicalLine(containing: 0).text == "prompt> x")
    }

    /// Fills 20 rows with markers, writes a footer over rows 15–17, and
    /// leaves the cursor on row 8 — everything below the cursor must survive.
    private func gridWithFooterBelowCursor() -> Grid {
        var grid = Grid(rows: 20, columns: 80, scrollbackLimit: 1_000)
        for row in 0..<20 {
            grid.moveCursor(row: row, column: 0)
            write("row-\(row)", to: &grid)
        }
        for (row, footer) in [(15, "FOOTER-1"), (16, "FOOTER-2"), (17, "FOOTER-3")] {
            grid.moveCursor(row: row, column: 0)
            write(footer, to: &grid)
        }
        grid.moveCursor(row: 8, column: 4)
        return grid
    }

    private func expectedRowsWithFooter() -> [String] {
        var expected = (0..<20).map { "row-\($0)" }
        expected[15] = "FOOTER-1"
        expected[16] = "FOOTER-2"
        expected[17] = "FOOTER-3"
        return expected
    }

    @Test("a row shrink at the same width keeps the rows below the cursor")
    func rowShrinkKeepsRowsBelowCursor() {
        var grid = gridWithFooterBelowCursor()

        grid.resize(rows: 10, columns: 80)

        #expect(grid.scrollback.count == 10)
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == expectedRowsWithFooter())
        // The cursor moved up with the rows and may leave the screen.
        #expect(grid.cursor == Cursor(row: 0, column: 4))
    }

    @Test("a row shrink with a column change keeps the rows below the cursor")
    func rowShrinkWithColumnChangeKeepsRowsBelowCursor() {
        var grid = gridWithFooterBelowCursor()

        grid.resize(rows: 10, columns: 72)

        #expect(grid.scrollback.count == 10)
        #expect(joinedText(of: grid).filter { !$0.isEmpty } == expectedRowsWithFooter())
        #expect(grid.cursor == Cursor(row: 0, column: 4))
    }

    @Test("growing the row count keeps the rows below the cursor")
    func growingRowsKeepsRowsBelowCursor() {
        var grid = gridWithFooterBelowCursor()

        grid.resize(rows: 24, columns: 80)

        #expect(joinedText(of: grid).filter { !$0.isEmpty } == expectedRowsWithFooter())
        #expect(grid.cursor == Cursor(row: 8, column: 4))
    }
}

extension ReflowTests {
    @Test("the cursor follows either half of a wide pair and the narrow cell after it", arguments: [2, 3, 4])
    func cursorFollowsWidePair(column: Int) {
        var grid = Grid(rows: 3, columns: 6)
        write("aa中x", to: &grid)
        grid.moveCursor(row: 0, column: column)
        #expect(grid.cursor == Cursor(row: 0, column: column))
        #expect(grid[0, 3].attributes.contains(.wideSpacer))
        var control = grid
        write("Y", to: &control)

        for _ in 0..<2 {
            grid.resize(rows: 3, columns: 3)
            #expect(grid.line(0).wrapped)
            #expect(grid[1, 0].attributes.contains(.wide))
            #expect(grid[1, 1].attributes.contains(.wideSpacer))
            #expect(grid.cursor == Cursor(row: 1, column: column - 2))
            #expect(!grid.pendingWrap)

            grid.resize(rows: 3, columns: 6)
            #expect(grid.cursor == Cursor(row: 0, column: column))
            #expect(!grid.pendingWrap)
        }
        write("Y", to: &grid)
        #expect(grid.line(0).cells == control.line(0).cells)
    }

    @Test("both halves follow the demoted character on a one-column screen", arguments: [2, 3])
    func cursorFollowsDemotedPair(column: Int) {
        var grid = Grid(rows: 4, columns: 6)
        write("aa中x", to: &grid)
        grid.moveCursor(row: 0, column: column)

        grid.resize(rows: 4, columns: 1)
        #expect(grid.cursor == Cursor(row: 2, column: 0))
        #expect(grid[2, 0].scalar == UnicodeScalar("中").value)
        #expect(grid[2, 0].attributes.isDisjoint(with: .widePair))
        #expect(!grid.pendingWrap)
        grid.resize(rows: 4, columns: 6)
        #expect(grid.cursor == Cursor(row: 0, column: 2))
        #expect(joinedText(of: grid).joined() == "aa中x")
    }

    @Test("the spacer stays on screen while the marked prefix moves into history")
    func spacerAcrossScrollbackBoundary() {
        var grid = Grid(rows: 1, columns: 6, scrollbackLimit: 10)
        grid.setMark(.prompt, atAbsoluteRow: 0)
        write("aa中x", to: &grid)
        grid.moveCursor(row: 0, column: 3)

        grid.resize(rows: 1, columns: 3)
        #expect(grid.scrollback.count == 1)
        #expect(grid.documentLine(-1).wrapped)
        #expect(grid.documentLine(-1).mark == .prompt)
        #expect(grid.cursor == Cursor(row: 0, column: 1))
        #expect(grid[0, 1].attributes.contains(.wideSpacer))
        grid.resize(rows: 1, columns: 6)
        #expect(grid.scrollback.count == 0)
        #expect(grid.line(0).mark == .prompt)
        #expect(grid.cursor == Cursor(row: 0, column: 3))
        #expect(joinedText(of: grid) == ["aa中x"])
    }

    @Test("only a pending wrap moves the cursor past a pair at the margin", arguments: [false, true])
    func pendingWrapAfterWidePair(pending: Bool) {
        var grid = Grid(rows: 3, columns: 4)
        write("aa中", to: &grid)
        if !pending { grid.backspace() }  // Disarm the wrap without moving off the spacer.
        #expect(grid.cursor == Cursor(row: 0, column: 3))
        #expect(grid.pendingWrap == pending)

        grid.resize(rows: 3, columns: 2)
        #expect(grid.cursor == Cursor(row: 1, column: 1))
        #expect(grid.pendingWrap == pending)
        grid.resize(rows: 3, columns: 6)
        #expect(grid.cursor == Cursor(row: 0, column: pending ? 4 : 3))
        #expect(!grid.pendingWrap)
        write("x", to: &grid)
        #expect(joinedText(of: grid).joined() == (pending ? "aa中x" : "aa x"))
    }
}
