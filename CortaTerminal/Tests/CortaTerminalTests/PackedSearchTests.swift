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

@Suite("Search over packed history")
struct PackedSearchTests {
    @Test func directRowsKeepColumnsWithoutBleedingAcrossBoundaries() {
        var terminal = Terminal(rows: 4, columns: 70, scrollbackLimit: 2_051)
        for index in 0..<2_100 {
            terminal.feed(Array("A\(index)             aaa-fox-FOX zz\r\n".utf8))
        }
        terminal.compressColdScrollback()
        let grid = terminal.grid
        let last = Search.find("fox", in: grid, maxMatches: 3, from: -2)
        #expect(last.map { $0.start.row } == [-3, -2, -2])
        #expect(last.map { $0.start.column } == [26, 22, 26])
        #expect(Search.find("zzA", in: grid).isEmpty)
        let hits = Search.find("aa", in: grid, maxMatches: 3, from: -2)
        #expect(hits.map { $0.start.column } == [19, 19, 19])
        #expect(Search.find("FOX", in: grid, caseSensitive: true, from: -1).count == 2_051)
    }

    @Test func decoratedWhitespaceUnicodeAndWrapChainsTakeTheSamePositions() {
        var terminal = Terminal(rows: 4, columns: 12, scrollbackLimit: 600)
        let lines = String(repeating: "界ab e\u{301} foxbar\u{1B}[41m  \u{1B}[0m\r\n", count: 140)
        terminal.feed(Array(lines.utf8))
        let grid = terminal.grid
        let hits = Search.find("foxbar", in: grid)
        #expect(hits.count == 140)
        #expect(hits.allSatisfy { Selection.text(of: $0, in: grid) == "foxbar" })
        #expect(Search.find("foxbar ", in: grid).isEmpty)
    }
}
