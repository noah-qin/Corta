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

/// The selection model: wrap joining on copy, trailing-blank
/// trimming, word and logical-line expansion, and anchoring to the document
/// while output scrolls the viewport.
private func point(_ row: Int, _ column: Int) -> SelectionPoint {
    SelectionPoint(row: row, column: column)
}

@Suite("Selection")
struct SelectionTests {
    // MARK: - Copy semantics

    @Test("a soft-wrapped line copies as one line with no inserted newline")
    func wrappedLineCopiesAsOneLine() {
        var terminal = Terminal(rows: 5, columns: 10)
        terminal.feed(Array("abcdefghijklmnopqrstuvwxy".utf8))
        let grid = terminal.grid
        // The 25-character command occupies rows 0-2, the first two wrapped.
        #expect(grid.line(0).wrapped)
        #expect(grid.line(1).wrapped)
        #expect(!grid.line(2).wrapped)

        let range = SelectionRange(anchor: point(0, 0), head: point(2, 4))
        #expect(Selection.text(of: range, in: grid) == "abcdefghijklmnopqrstuvwxy")
    }

    @Test("trailing blanks are trimmed from each copied line")
    func trailingBlanksAreTrimmed() {
        var terminal = Terminal(rows: 5, columns: 10)
        terminal.feed(Array("abc\r\nde\r\n".utf8))
        let grid = terminal.grid

        // Full-width selections: the unwritten cells past "abc"/"de" must
        // not become trailing spaces on the clipboard.
        let range = SelectionRange(anchor: point(0, 0), head: point(1, 9))
        #expect(Selection.text(of: range, in: grid) == "abc\nde")
    }

    @Test("a hard newline between rows becomes one newline")
    func hardNewlinesSeparateLines() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("one\r\ntwo\r\nthree".utf8))
        let range = SelectionRange(anchor: point(0, 0), head: point(2, 4))
        #expect(Selection.text(of: range, in: terminal.grid) == "one\ntwo\nthree")
    }

    /// A narrowing resize can leave an anchor past the last column; its row
    /// then contributes nothing, and the copy neither traps nor loses the rest.
    @Test("a selection starting past the last column copies the rows after it")
    func selectionStartingPastTheLastColumn() {
        var terminal = Terminal(rows: 5, columns: 10)
        terminal.feed(Array("abc\r\ndef".utf8))
        let range = SelectionRange(anchor: point(0, 15), head: point(1, 2))
        #expect(Selection.text(of: range, in: terminal.grid) == "\ndef")
    }

    @Test("a wide character's spacer cell contributes no stray space")
    func wideSpacerCopiesNothing() {
        var terminal = Terminal(rows: 5, columns: 10)
        terminal.feed(Array("中文x".utf8))
        let grid = terminal.grid
        #expect(grid.line(0)[1].attributes.contains(.wideSpacer))
        #expect(grid.line(0)[3].attributes.contains(.wideSpacer))

        let range = SelectionRange(anchor: point(0, 0), head: point(0, 4))
        #expect(Selection.text(of: range, in: grid) == "中文x")
    }

    @Test("a grapheme cluster copies whole, not just its base scalar")
    func graphemeClusterCopiesWhole() {
        var terminal = Terminal(rows: 5, columns: 10)
        // "e" + combining acute (U+0301): one cell, two scalars.
        terminal.feed(Array("e\u{301}x".utf8))
        let grid = terminal.grid
        #expect(!grid.line(0)[0].grapheme.isNone)

        let range = SelectionRange(anchor: point(0, 0), head: point(0, 1))
        #expect(Selection.text(of: range, in: grid) == "e\u{301}x")
    }

    // MARK: - Word selection

    @Test("a path selects as one word")
    func pathSelectsAsOneWord() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("open /usr/local/bin/tool-x.y done".utf8))
        let grid = terminal.grid

        // A click anywhere inside the path...
        let range = Selection.range(at: point(0, 12), unit: .word, in: grid)
        #expect(Selection.text(of: range, in: grid) == "/usr/local/bin/tool-x.y")
        #expect(range.start == point(0, 5))
        #expect(range.end == point(0, 27))
    }

    @Test("word characters are letters, digits, and _ - . /")
    func wordCharacterClassification() {
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "a"))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "Z"))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "7"))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "_"))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "-"))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "."))))
        #expect(Selection.isWordScalar(UInt32(UInt8(ascii: "/"))))
        #expect(!Selection.isWordScalar(UInt32(UInt8(ascii: " "))))
        #expect(!Selection.isWordScalar(UInt32(UInt8(ascii: ":"))))
        #expect(!Selection.isWordScalar(UInt32(UInt8(ascii: "("))))
        #expect(!Selection.isWordScalar(UInt32(UInt8(ascii: "="))))
        // Non-ASCII letters are letters.
        #expect(Selection.isWordScalar(0x4E2D))  // 中
    }

    @Test("a click on a non-word character selects only that cell")
    func clickOnNonWordSelectsOneCell() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("foo (bar)".utf8))
        let grid = terminal.grid

        let range = Selection.range(at: point(0, 4), unit: .word, in: grid)
        #expect(range.start == point(0, 4))
        #expect(range.end == point(0, 4))
    }

    @Test("a word split across a soft wrap selects whole")
    func wordSpanningAWrapSelectsWhole() {
        var terminal = Terminal(rows: 5, columns: 10)
        // "x longfile" fills row 0; "path" starts row 1 — one wrapped word.
        terminal.feed(Array("x longfilepath y".utf8))
        let grid = terminal.grid
        #expect(grid.line(0).wrapped)

        let range = Selection.range(at: point(1, 2), unit: .word, in: grid)
        #expect(Selection.text(of: range, in: grid) == "longfilepath")
        #expect(range.start == point(0, 2))
        #expect(range.end == point(1, 3))
    }

    // MARK: - Logical-line selection

    @Test("triple-click selects the logical line across wraps")
    func tripleClickSelectsLogicalLine() {
        var terminal = Terminal(rows: 6, columns: 10)
        terminal.feed(Array("ls\r\nabcdefghijklmnopqrstuvwxy\r\nnext".utf8))
        let grid = terminal.grid

        // A click on any of rows 1-3 (the wrapped command) selects all of it.
        for row in 1...3 {
            let range = Selection.range(at: point(row, 3), unit: .logicalLine, in: grid)
            #expect(range.start == point(1, 0))
            #expect(range.end == point(3, 9))
        }
        let range = Selection.range(at: point(2, 3), unit: .logicalLine, in: grid)
        #expect(Selection.text(of: range, in: grid) == "abcdefghijklmnopqrstuvwxy")

        // The rows before and after are logical lines of their own.
        let before = Selection.range(at: point(0, 1), unit: .logicalLine, in: grid)
        #expect(before.start == point(0, 0))
        #expect(before.end == point(0, 9))
        let after = Selection.range(at: point(4, 1), unit: .logicalLine, in: grid)
        #expect(after.start == point(4, 0))
        #expect(after.end == point(4, 9))
    }

    @Test("a word drag extends word by word from the anchor")
    func wordDragExtendsByWords() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("alpha beta gamma".utf8))
        let grid = terminal.grid

        // Anchor inside "alpha", drag into "gamma": whole words both ends.
        let range = Selection.range(from: point(0, 2), to: point(0, 12), unit: .word, in: grid)
        #expect(range.start == point(0, 0))
        #expect(range.end == point(0, 15))
        #expect(Selection.text(of: range, in: grid) == "alpha beta gamma")
    }

    // MARK: - Anchoring

    @Test("a selection survives output scrolling the viewport")
    func selectionSurvivesScrolling() {
        var terminal = Terminal(rows: 4, columns: 10, scrollbackLimit: 100)
        terminal.feed(Array("target\r\n".utf8))
        let before = terminal.grid

        let range = SelectionRange(anchor: point(0, 0), head: point(0, 5))
        #expect(Selection.text(of: range, in: before) == "target")

        // Ten more lines push "target" off the screen into the scrollback.
        for i in 0..<10 {
            terminal.feed(Array("filler\(i)\r\n".utf8))
        }
        let after = terminal.grid
        let growth = after.scrollback.count - before.scrollback.count
        #expect(growth > 0)

        let shifted = range.shifted(byScrollbackGrowth: growth)
        #expect(shifted.start.row < 0, "the line now lives in the scrollback")
        #expect(Selection.text(of: shifted, in: after) == "target")
    }

    @Test("a selection over scrollback rows reads history")
    func selectionOverScrollbackRows() {
        var terminal = Terminal(rows: 3, columns: 10, scrollbackLimit: 100)
        for i in 0..<6 {
            terminal.feed(Array("line\(i)abc\r\n".utf8))
        }
        let grid = terminal.grid
        // "line0abc" is the oldest history line: with N lines pushed, it is
        // document row -(count), the row just above the screen is -1.
        let count = grid.scrollback.count
        #expect(count == 4)
        let range = SelectionRange(anchor: point(-count, 0), head: point(-count, 8))
        #expect(Selection.text(of: range, in: grid) == "line0abc")
    }

    @Test("a stale selection past retained history reads as blank, never traps")
    func outOfRangeRowsAreSafe() {
        var terminal = Terminal(rows: 3, columns: 10, scrollbackLimit: 100)
        terminal.feed(Array("hi\r\n".utf8))
        let grid = terminal.grid
        let range = SelectionRange(anchor: point(-500, 0), head: point(-499, 9))
        #expect(Selection.text(of: range, in: grid) == "\n")
    }

    @Test("ranges normalize drag direction")
    func rangesNormalize() {
        let range = SelectionRange(anchor: point(3, 5), head: point(1, 2))
        #expect(range.start == point(1, 2))
        #expect(range.end == point(3, 5))
    }

    /// The anchoring case `scrollback.count` could not express.
    ///
    /// Once the ring is full every push evicts a row, so the count stops
    /// moving while the document keeps moving underneath the selection.
    /// Anchored on `totalPushed` instead, the shift stays right and the
    /// highlight still covers the text it was dragged over.
    @Test("a selection tracks its text through a flood past ring capacity")
    func selectionSurvivesAFullRingFlooding() {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 8)
        terminal.feed(Array("target\r\n".utf8))
        // The line is still on the screen: row 0, before anything scrolled.
        let anchor = terminal.grid.scrollback.totalPushed
        let range = SelectionRange(anchor: point(0, 0), head: point(0, 5))
        #expect(Selection.text(of: range, in: terminal.grid) == "target")

        // Twenty more lines: well past both the 4-row screen and the 8-line
        // ring, so the count has long since saturated.
        for index in 0..<20 { terminal.feed(Array("filler \(index)\r\n".utf8)) }
        #expect(terminal.grid.scrollback.count == 8)
        #expect(terminal.grid.scrollback.totalPushed > 8)

        let growth = terminal.grid.scrollback.totalPushed - anchor
        let shifted = range.shifted(byScrollbackGrowth: growth)
        // "target" has aged out of an 8-line ring by now, so what the shift
        // has to get right is that the row is *gone* rather than pointing at
        // some other line's text.
        #expect(shifted.start.row < -terminal.grid.scrollback.count)
    }

    @Test("a selection tracks its text while the ring is still filling")
    func selectionTracksTextWhileTheRingFills() {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 100)
        terminal.feed(Array("target\r\n".utf8))
        let anchor = terminal.grid.scrollback.totalPushed
        let range = SelectionRange(anchor: point(0, 0), head: point(0, 5))

        for index in 0..<20 { terminal.feed(Array("filler \(index)\r\n".utf8)) }

        let growth = terminal.grid.scrollback.totalPushed - anchor
        let shifted = range.shifted(byScrollbackGrowth: growth)
        #expect(Selection.text(of: shifted, in: terminal.grid) == "target")
    }
}

// MARK: - Wide selection endpoints

extension SelectionTests {
    @Test("either half of a wide character picks the same complete glyph")
    func wideCharacterEndpoints() {
        var terminal = Terminal(rows: 3, columns: 8)
        terminal.feed(Array("中🙂e\u{301}a界".utf8))
        let grid = terminal.grid
        for (lead, glyph) in [(0, "中"), (2, "🙂"), (6, "界")] {
            for column in lead...(lead + 1) {
                let hit = Selection.range(at: point(0, column), unit: .character, in: grid)
                #expect(hit.start == point(0, lead))
                #expect(hit.end == point(0, lead + 1))
                #expect(Selection.text(of: hit, in: grid) == glyph)
            }
        }
        let accent = Selection.range(at: point(0, 4), unit: .character, in: grid)
        #expect(accent.start == accent.end)
        #expect(Array(Selection.text(of: accent, in: grid).utf8) == Array("e\u{301}".utf8))
    }

    @Test("both drag directions include the wide glyphs touched at either end")
    func wideDragInBothDirections() {
        var terminal = Terminal(rows: 3, columns: 10)
        terminal.feed(Array("A中🙂文Z".utf8))
        let grid = terminal.grid
        for (first, last) in [(2, 5), (5, 2), (1, 6), (6, 1)] {
            let range = Selection.range(from: point(0, first), to: point(0, last), unit: .character, in: grid)
            #expect(range.start == point(0, 1))
            #expect(range.end == point(0, 6))
            #expect(Selection.text(of: range, in: grid) == "中🙂文")
        }
        // Explicit and column selections retain their exact cell bounds.
        let raw = SelectionRange(anchor: point(0, 2), head: point(0, 5))
        let block = SelectionRange(rectangleFrom: point(0, 5), to: point(0, 2))
        #expect(Selection.text(of: raw, in: grid) == "🙂文")
        #expect(Selection.text(of: block, in: grid) == "🙂文")
        #expect(block.isRectangular && block.start == raw.start && block.end == raw.end)
    }

    @Test("a word spans wide letters across a soft wrap into scrollback")
    func wideWordAcrossHistory() {
        var terminal = Terminal(rows: 3, columns: 6, scrollbackLimit: 10)
        terminal.feed(Array("ab中界同字!\r\nlast\r\n".utf8))
        let grid = terminal.grid
        #expect(grid.scrollback.count == 1)
        for hit in [point(-1, 0), point(-1, 5), point(0, 0), point(0, 3)] {
            let range = Selection.range(at: hit, unit: .word, in: grid)
            #expect(range.start == point(-1, 0))
            #expect(range.end == point(0, 3))
            #expect(Selection.text(of: range, in: grid) == "ab中界同字")
        }
        let cross = Selection.range(from: point(0, 0), to: point(-1, 5), unit: .character, in: grid)
        #expect(Selection.text(of: cross, in: grid) == "界同")
    }

    @Test("wide non-words stay whole and separate neighbouring words")
    func wideWordBoundaries() {
        var terminal = Terminal(rows: 3, columns: 16)
        terminal.feed(Array("中文🙂ab 空格".utf8))
        let grid = terminal.grid
        for (column, text) in [(1, "中文"), (4, "🙂"), (5, "🙂"), (6, "ab"), (8, ""), (12, "空格")] {
            let range = Selection.range(at: point(0, column), unit: .word, in: grid)
            #expect(Selection.text(of: range, in: grid) == text)
        }
        let drag = Selection.range(from: point(0, 10), to: point(0, 3), unit: .word, in: grid)
        #expect(Selection.text(of: drag, in: grid) == "中文🙂ab 空格")
    }

    @Test("unused margin before a wide wrap is skipped, a typed space still breaks a word")
    func wordAcrossUnusedWideMargin() {
        for prefix in ["abcd", "abc "] {
            var terminal = Terminal(rows: 3, columns: 5)
            terminal.feed(Array((prefix + "中文").utf8))
            let grid = terminal.grid
            #expect(grid.line(0).wrapped)
            let left = Selection.range(at: point(0, 0), unit: .word, in: grid)
            let right = Selection.range(at: point(1, 1), unit: .word, in: grid)
            #expect(Selection.text(of: left, in: grid) == (prefix == "abcd" ? "abcd中文" : "abc"))
            #expect(Selection.text(of: right, in: grid) == (prefix == "abcd" ? "abcd中文" : "中文"))
        }
    }
}
