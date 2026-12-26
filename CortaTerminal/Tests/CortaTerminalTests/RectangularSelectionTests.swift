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

struct RectangularSelectionTests {
    private let box = SelectionRange(rectangleFrom: .init(row: 2, column: 1), to: .init(row: 0, column: 2))

    @Test func copyKeepsOnlyRequestedColumnsAcrossSoftWraps() {
        var terminal = Terminal(rows: 3, columns: 4)
        terminal.feed(Array("abcdEFGHijK".utf8))
        let grid = terminal.grid
        #expect(box.isRectangular)
        #expect(box.start == .init(row: 0, column: 1))
        #expect(box.end == .init(row: 2, column: 2))
        #expect(Selection.text(of: box, in: grid) == "bc\nFG\njK")
        #expect(Selection.firstNonemptyLine(of: box, in: grid) == "bc")
        let linear = SelectionRange(start: box.start, end: box.end)
        #expect(Selection.text(of: linear, in: grid) == "bcdEFGHijK")
    }

    @Test func preservesGraphemesAndReanchorsWithoutChangingShape() {
        var terminal = Terminal(rows: 3, columns: 9)
        terminal.feed(Array("a界D\r\ne🙂z\r\n-e\u{301}x".utf8))
        let expected = "界\n🙂\ne\u{301}x"
        let content = Selection.content(of: box, in: terminal.grid)
        #expect(Selection.text(of: box, in: terminal.grid) == expected)
        terminal.feed(Array("\r\nmore".utf8))
        #expect(Selection.isUnchanged(content, in: terminal.grid))
        let scrolled = box.reanchored(from: 0, to: terminal.grid.scrollback.totalPushed)
        #expect(scrolled == box.shifted(byScrollbackGrowth: 1))
        #expect(scrolled.isRectangular)
        #expect(Selection.text(of: scrolled, in: terminal.grid) == expected)
    }

    @Test func detectsChangesInsideTheBoxOnly() {
        var terminal = Terminal(rows: 3, columns: 12)
        terminal.feed(Array("A00D\r\nB11E\r\nC22F".utf8))
        let content = Selection.content(of: box, in: terminal.grid)
        terminal.feed(Array("\u{1B}[2;1HX\u{1B}[2;4HY".utf8))
        #expect(Selection.isUnchanged(content, in: terminal.grid))
        terminal.feed(Array("\u{1B}[2;2HZ".utf8))
        #expect(!Selection.isUnchanged(content, in: terminal.grid))
    }
}
