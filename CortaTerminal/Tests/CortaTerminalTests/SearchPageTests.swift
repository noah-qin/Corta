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

@Suite("Bounded logical-line pages")
struct SearchPageTests {
    @Test func commandRangesSkipUnrelatedRowsWithoutLosingAnOlderHit() throws {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 300)
        for index in 0..<120 { terminal.feed(Array("hit \(index)\r\n".utf8)) }
        let grid = terminal.grid
        let base = grid.scrollback.totalPushed
        let ranges = [88, 2, 4, 119].map { ($0 - base)...($0 - base) }
        let page = Search.linePage("hit", in: grid, limit: 2, within: ranges)
        #expect(page.hits.map(\.excerpt) == ["hit 119", "hit 88"])
        let cursor = try #require(page.older)
        let next = Search.linePage("hit", in: grid, from: cursor, limit: 2, within: ranges)
        #expect(next.hits.map(\.excerpt) == ["hit 4", "hit 2"])
        #expect(next.older == nil)
        #expect(Search.linePage("hit", in: grid, within: []).hits.isEmpty)
    }

    @Test func commandScopeNeverMatchesAPartialWrappedLine() {
        var terminal = Terminal(rows: 4, columns: 10)
        terminal.feed(Array("abcd构建Error[1]\r\nend".utf8))
        #expect(Search.linePage("Error", in: terminal.grid, within: [0...1]).hits.count == 1)
        #expect(Search.linePage("Error", in: terminal.grid, within: [0...0, 1...1]).hits.isEmpty)
        #expect(Search.linePage("abcd", in: terminal.grid, within: [0...0]).hits.isEmpty)
    }

    @Test func literalAcrossWrapsAndWideCharacters() throws {
        var terminal = Terminal(rows: 4, columns: 10)
        terminal.feed(Array("abcd构建Error[1]\r\nend".utf8))
        let page = Search.linePage("建error[1]", in: terminal.grid)
        let hit = try #require(page.hits.first)
        #expect(page.hits.count == 1)
        #expect(hit.excerpt == "abcd构建Error[1]")
        let range = try #require(hit.resolve("建error[1]", in: terminal.grid))
        #expect(range.start.row < range.end.row)
        #expect(Selection.text(of: range, in: terminal.grid) == "建Error[1]")
        #expect(hit.resolve("other", in: terminal.grid) == nil)
        #expect(page.older == nil && !page.skippedLongLines)
    }

    @Test func oneResultPerLineAndPreciseContinuation() throws {
        var terminal = Terminal(rows: 3, columns: 20, scrollbackLimit: 300)
        for index in 0..<120 { terminal.feed(Array("hit \(index) hit\r\n".utf8)) }
        let page = Search.linePage("hit", in: terminal.grid, limit: .max)
        #expect(page.hits.count == Search.pageMatchLimit)
        let newest = try #require(page.hits.first)
        #expect(newest.excerpt == "hit 119 hit")
        let position = try #require(newest.resolve("hit", in: terminal.grid))
        #expect(position.start.column == 8)
        #expect(newest.rowNumber == 120)
        let cursor = try #require(page.older)
        terminal.feed(Array("later hit\r\nlater hit\r\n".utf8))
        let moved = try #require(newest.resolve("hit", in: terminal.grid))
        #expect(moved.start.row == position.start.row - 2)
        let older = Search.linePage("hit", in: terminal.grid, from: cursor)
        #expect(older.hits.map(\.excerpt) == (0..<20).reversed().map { "hit \($0) hit" })
        #expect(older.older == nil && !older.expired)
    }

    @Test func samePositionRewriteReflowAndEvictionInvalidateHits() throws {
        var terminal = Terminal(rows: 2, columns: 20, scrollbackLimit: 2)
        terminal.feed(Array("error old".utf8))
        let hit = try #require(Search.linePage("error", in: terminal.grid).hits.first)
        terminal.feed(Array("\rerror new".utf8))
        #expect(hit.resolve("error", in: terminal.grid) == nil)
        terminal.feed(Array("\r\nerror other".utf8))
        let page = Search.linePage("error", in: terminal.grid, limit: 1)
        let cursor = try #require(page.older)
        let second = try #require(page.hits.first)
        var resized = terminal
        resized.resize(rows: 3, columns: 30)
        #expect(second.resolve("error", in: resized.grid) == nil)
        #expect(Search.linePage("error", in: resized.grid, from: cursor).expired)
        terminal.feed(Array(String(repeating: "\r\nerror other", count: 8).utf8))
        #expect(second.resolve("error", in: terminal.grid) == nil)
        #expect(Search.linePage("error", in: terminal.grid, from: cursor).expired)
    }

    @Test func overlongLineAndCancellationDoNotLoseEarlierMatches() throws {
        var terminal = Terminal(rows: 5, columns: 64)
        terminal.feed(Array(("find me\r\n" + String(repeating: "x", count: 20_000) + "find me").utf8))
        var polls = 0
        let page = Search.linePage("find me", in: terminal.grid) {
            polls += 1
            return polls > 5
        }
        #expect(polls == 6)
        #expect(page.skippedLongLines && page.hits.isEmpty)
        let cursor = try #require(page.older)
        let older = Search.linePage("find me", in: terminal.grid, from: cursor)
        #expect(older.hits.map(\.excerpt) == ["find me"])
        #expect(older.older == nil)
    }

    @Test func cancelledPageCanResumeAfterMoreOutputWithoutIncludingNewHits() throws {
        var terminal = Terminal(rows: 3, columns: 12, scrollbackLimit: 20)
        for index in 0..<8 { terminal.feed(Array("hit \(index)\r\n".utf8)) }
        let first = Search.linePage("hit", in: terminal.grid, limit: 2)
        #expect(first.hits.map(\.excerpt) == ["hit 7", "hit 6"])
        let cursor = try #require(first.older)
        let cancelled = Search.linePage("hit", in: terminal.grid, from: cursor) { true }
        #expect(cancelled.hits.isEmpty && !cancelled.expired)
        let retry = try #require(cancelled.older)
        terminal.feed(Array("hit later\r\n".utf8))
        let rest = Search.linePage("hit", in: terminal.grid, from: retry)
        #expect(rest.hits.map(\.excerpt) == (0..<6).reversed().map { "hit \($0)" })
        #expect(rest.older == nil && !rest.expired)
    }

    @Test func denseBatchesAndWrapsAgreeWithPlainFind() throws {
        var terminal = Terminal(rows: 5, columns: 13)
        for index in 0..<600 {
            let prefix = String(repeating: "a", count: index % 37)
            let suffix = index.isMultiple(of: 3) ? "hit HIT hit" : "构建hit"
            terminal.feed(Array("\(prefix)\(suffix)\r\n".utf8))
        }
        terminal.compressColdScrollback()
        let grid = terminal.grid
        let all = Search.find("hit", in: grid)
        var seen: Set<Int> = []
        let expected = all.reversed().filter {
            seen.insert(grid.logicalLine(containing: $0.start.row).lastRow).inserted
        }
        var actual: [SelectionRange] = []
        var cursor: Search.LineCursor?
        repeat {
            let page = Search.linePage("hit", in: grid, from: cursor, limit: 7)
            #expect(!page.skippedLongLines && !page.expired)
            for hit in page.hits {
                let match = try #require(hit.resolve("hit", in: grid))
                actual.append(match)
            }
            cursor = page.older
            try #require(actual.count <= expected.count)
        } while cursor != nil
        #expect(actual == expected)
    }

    @Test func boundedQueryAndInertExcerpt() throws {
        var terminal = Terminal(rows: 8, columns: 100)
        terminal.feed(Array(("test\u{202E}" + String(repeating: "文", count: 200)).utf8))
        let excerpt = try #require(Search.linePage("test", in: terminal.grid).hits.first?.excerpt)
        #expect(excerpt.hasPrefix("test"))
        #expect(excerpt.utf8.count <= 259)
        #expect(!excerpt.unicodeScalars.contains(where: { $0.properties.isBidiControl }))
        let tooLong = String(repeating: "文", count: 180)
        #expect(Search.linePage(tooLong, in: terminal.grid).hits.isEmpty)
        #expect(Search.linePage("", in: terminal.grid).hits.isEmpty)
        #expect(Search.linePage("test", in: terminal.grid, limit: 0).hits.isEmpty)
    }

    @Test func longMatchStaysInsideTheExcerpt() throws {
        var terminal = Terminal(rows: 4, columns: 80)
        let query = String(repeating: "Q", count: 80)
        terminal.feed(Array(("lead " + query + " tail").utf8))
        let excerpt = try #require(Search.linePage(query, in: terminal.grid).hits.first?.excerpt)
        #expect(excerpt.contains(query) || excerpt.contains(String(query.prefix(60))))
        #expect(excerpt.utf8.count <= 259)
    }
}
