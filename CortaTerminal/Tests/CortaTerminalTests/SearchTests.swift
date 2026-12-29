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

import Darwin
import Foundation
import Testing

@testable import CortaTerminal

/// Scrollback search: case-insensitive by default, matches over
/// logical lines so a wrap boundary doesn't split a match.
@Suite("Search")
struct SearchTests {
    @Test("finds a plain match on one row")
    func plainMatch() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("hello world".utf8))
        let matches = Search.find("world", in: terminal.grid)
        #expect(matches.count == 1)
        #expect(matches[0].start == SelectionPoint(row: 0, column: 6))
        #expect(matches[0].end == SelectionPoint(row: 0, column: 10))
    }

    @Test("is case-insensitive by default")
    func caseInsensitiveByDefault() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("Hello World".utf8))
        #expect(Search.find("world", in: terminal.grid).count == 1)
        #expect(Search.find("WORLD", in: terminal.grid).count == 1)
    }

    @Test("case-sensitive search excludes a differently-cased match")
    func caseSensitiveOptIn() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("Hello World".utf8))
        #expect(Search.find("world", in: terminal.grid, caseSensitive: true).isEmpty)
        #expect(Search.find("World", in: terminal.grid, caseSensitive: true).count == 1)
    }

    @Test("a match spanning a soft wrap is found whole")
    func matchSpansSoftWrap() {
        var terminal = Terminal(rows: 5, columns: 8)
        // "abcdefgh" wraps into "abcdefgh" over two rows at 8 columns... use
        // a query that straddles the wrap boundary.
        terminal.feed(Array("1234567890".utf8))  // wraps at column 8: "12345678"/"90"
        let matches = Search.find("7890", in: terminal.grid)
        #expect(matches.count == 1)
        #expect(matches[0].start == SelectionPoint(row: 0, column: 6))
        #expect(matches[0].end == SelectionPoint(row: 1, column: 1))
    }

    @Test("finds multiple matches on the same logical line")
    func multipleMatchesOnOneLine() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("cat and cat and cat".utf8))
        let matches = Search.find("cat", in: terminal.grid)
        #expect(matches.count == 3)
    }

    @Test("finds a match already in scrollback")
    func matchInScrollback() {
        var terminal = Terminal(rows: 2, columns: 20, scrollbackLimit: 10)
        terminal.feed(Array("findme\r\nsecond\r\nthird".utf8))
        #expect(terminal.grid.scrollback.count >= 1)
        let matches = Search.find("findme", in: terminal.grid)
        #expect(matches.count == 1)
        #expect(matches[0].start.row < 0)
    }

    @Test("an empty query matches nothing")
    func emptyQueryMatchesNothing() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("hello".utf8))
        #expect(Search.find("", in: terminal.grid).isEmpty)
    }

    @Test("no match returns an empty array without trapping")
    func noMatch() {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("hello".utf8))
        #expect(Search.find("goodbye", in: terminal.grid).isEmpty)
    }

    // The cap, cooperative cancellation, newest-first collection
    // and the bounded long-line scan.

    @Test("matches report oldest first, left to right within a line")
    func resultOrder() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("aa bb aa\r\ncc aa".utf8))
        let matches = Search.find("aa", in: terminal.grid)
        #expect(
            matches.map(\.start) == [
                SelectionPoint(row: 0, column: 0),
                SelectionPoint(row: 0, column: 6),
                SelectionPoint(row: 1, column: 3),
            ])
    }

    @Test("the match cap keeps the newest matches")
    func capKeepsNewestMatches() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("aa first\r\naa second\r\naa third".utf8))
        let matches = Search.find("aa", in: terminal.grid, maxMatches: 2)
        #expect(matches.count == 2)
        // The oldest of the three is the one dropped, and the kept pair
        // still reports oldest first.
        #expect(matches[0].start.row == 1)
        #expect(matches[1].start.row == 2)
    }

    @Test("a stop that is already true scans nothing")
    func cancellationBeforeTheFirstLine() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("aa\r\naa\r\naa".utf8))
        #expect(Search.find("aa", in: terminal.grid, shouldStop: { true }).isEmpty)
    }

    @Test("a stop mid-sweep ends the scan cooperatively")
    func cancellationMidSweep() {
        var terminal = Terminal(rows: 5, columns: 40)
        terminal.feed(Array("aa\r\naa\r\naa".utf8))
        var calls = 0
        let matches = Search.find(
            "aa", in: terminal.grid,
            shouldStop: {
                calls += 1
                return calls > 2
            })
        // The sweep collects newest first, so the newest line's match was
        // found before the stop landed; the two older lines contribute
        // nothing — the oldest was never scanned at all.
        #expect(matches.map(\.start) == [SelectionPoint(row: 2, column: 0)])
    }

    @Test("a 1 MB match-dense logical line is bounded by the cap")
    func megabyteLongLineIsBounded() {
        var terminal = Terminal(rows: 50, columns: 120, scrollbackLimit: 20_000)
        terminal.feed([UInt8](repeating: UInt8(ascii: "a"), count: 1_000_000))
        let matches = Search.find("aa", in: terminal.grid, maxMatches: 100)
        #expect(matches.count == 100)
        // 1_000_000 characters over 120 columns: the chain's last row is
        // screen row 49 (8_334 rows, 50 on screen) holding the final 40
        // columns. The cap keeps the newest matches, so the last one ends
        // on the line's final character.
        #expect(matches.last?.end == SelectionPoint(row: 49, column: 39))
    }

    /// A near miss repeated along a long line: comparing from every start
    /// position read the line's length times the query's, and polled for
    /// cancellation only between lines.
    @Test("a near-miss query on a long line is linear and stops when asked")
    func nearMissOnALongLineStopsWhenAsked() {
        var terminal = Terminal(rows: 50, columns: 80, scrollbackLimit: 4096)
        terminal.feed([UInt8](repeating: UInt8(ascii: "a"), count: 131_072))
        let query = String(repeating: "a", count: 4095) + "b"
        let started = SuspendingClock.now
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let matches = Search.find(query, in: terminal.grid)
        let cpu = Duration.nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart)
        let elapsed = started.duration(to: .now)
        #expect(matches.isEmpty)
        // Keep the same bound on the scan's work even if a sanitizer
        // and other parallel tests compete for this thread's time.
        #expect(cpu < .seconds(2))
        let budget = isRunningUnderSanitizer ? testTimeout(2) : .seconds(2)
        #expect(elapsed < budget)

        var polls = 0
        _ = Search.find(query, in: terminal.grid, shouldStop: {
            polls += 1
            return polls > 1
        })
        // The first poll is before the line; the second, inside it, stops it.
        #expect(polls == 2)
    }

    /// The KMP scan reports what comparing at every position reported.
    @Test("the linear scan finds what a scan from every position finds")
    func linearScanMatchesTheNaiveOne() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let length = Int.random(in: 1...60, using: &generator)
            let line = String((0..<length).map { _ in "abA".randomElement(using: &generator)! })
            let query = String(
                (0..<Int.random(in: 1...4, using: &generator)).map { _ in
                    "ab".randomElement(using: &generator)!
                })
            var terminal = Terminal(rows: 3, columns: 80)
            terminal.feed(Array(line.utf8))
            let found = Search.find(query, in: terminal.grid).map(\.start.column)
            // Rightmost first, then wholly to its left; case-insensitive.
            var expected: [Int] = []
            let haystack = Array(line.lowercased().utf8)
            let needle = Array(query.utf8)
            var end = haystack.count
            var start = end - needle.count
            while start >= 0 {
                if Array(haystack[start..<(start + needle.count)]) == needle {
                    expected.append(start)
                    end = start
                    start = end - needle.count
                } else {
                    start -= 1
                }
            }
            #expect(found == expected.reversed(), "\(query) in \(line)")
        }
    }

    @Test("reversed logical-line iteration visits the same lines, backwards")
    func reversedIteration() {
        var terminal = Terminal(rows: 5, columns: 8, scrollbackLimit: 10)
        terminal.feed(Array("aaaabbbbcccc\r\ndd\r\nee".utf8))
        // The trailing "" is the empty row under the cursor — both
        // directions visit it.
        let forward = terminal.grid.logicalLines().map(\.text)
        #expect(forward == ["aaaabbbbcccc", "dd", "ee", ""])
        #expect(terminal.grid.reversedLogicalLines().map(\.text) == forward.reversed())
    }
}

/// Regular-expression search, with the budget and the cancellation the
/// substring path already had, plus the per-line bound that makes the
/// cancellation reachable at all.
@Suite struct RegexSearchTests {
    @Test func aMissedBacktrackingShapeStopsDuringTheMatchAttempt() {
        var terminal = Terminal(rows: 2, columns: 100)
        terminal.feed(Array(String(repeating: "a", count: 32).utf8))
        let start = SuspendingClock.now
        let result = Search.findRegex("^(a{1,3})+b$", in: terminal.grid,
            timeBudget: .milliseconds(30))
        #expect(result.timedOut)
        #expect(result.matches.isEmpty)
        #expect(start.duration(to: .now) < .seconds(1))
    }

    @Test func cancellationInterruptsAFailingMatchAttempt() {
        var terminal = Terminal(rows: 2, columns: 100)
        terminal.feed(Array(String(repeating: "a", count: 32).utf8))
        let start = SuspendingClock.now
        let result = Search.findRegex("^(a{1,3})+b$", in: terminal.grid,
            timeBudget: .seconds(2), shouldStop: { start.duration(to: .now) >= .milliseconds(30) })
        #expect(!result.timedOut)
        #expect(result.matches.isEmpty)
        #expect(start.duration(to: .now) < .seconds(1))
    }

    @Test func anAlreadyCancelledSearchDoesNotEnterTheEngine() {
        var terminal = Terminal(rows: 2, columns: 100)
        terminal.feed(Array(String(repeating: "a", count: 32).utf8))
        let result = Search.findRegex("^(a{1,3})+b$", in: terminal.grid,
            shouldStop: { true })
        #expect(result.matches.isEmpty)
        #expect(!result.timedOut)
    }
    private static func terminal(_ lines: [String], columns: Int = 40) -> Terminal {
        var terminal = Terminal(rows: 8, columns: columns, scrollbackLimit: 500)
        for line in lines { terminal.feed(Array("\(line)\r\n".utf8)) }
        return terminal
    }

    @Test("a pattern matches what a pattern should")
    func basicMatching() {
        let terminal = Self.terminal(["error 404", "error 500", "ok 200"])
        let result = Search.findRegex("error \\d+", in: terminal.grid)
        #expect(result.matches.count == 2)
        #expect(result.unsearchedLines == 0)
    }

    @Test("case sensitivity applies to patterns too")
    func caseSensitivity() {
        let terminal = Self.terminal(["Error", "error", "ERROR"])
        #expect(Search.findRegex("error", in: terminal.grid, caseSensitive: false).matches.count == 3)
        #expect(Search.findRegex("error", in: terminal.grid, caseSensitive: true).matches.count == 1)
    }

    /// Anchors work because matching runs per logical line, which is the same
    /// unit the substring path uses — a soft wrap is not a line boundary.
    @Test("anchors bind to logical lines")
    func anchors() {
        let terminal = Self.terminal(["alpha beta", "beta alpha"])
        #expect(Search.findRegex("^alpha", in: terminal.grid).matches.count == 1)
        #expect(Search.findRegex("alpha$", in: terminal.grid).matches.count == 1)
    }

    /// A half-typed pattern is the normal state of a pattern being typed.
    /// "Invalid" and "no matches" are different things and the caller has to
    /// be able to tell them apart.
    @Test("an invalid pattern is reported, not silently empty")
    func invalidPattern() {
        #expect(!Search.isValidRegex("(unclosed", caseSensitive: false))
        #expect(!Search.isValidRegex("", caseSensitive: false))
        #expect(Search.isValidRegex("a+b", caseSensitive: false))
        let terminal = Self.terminal(["anything"])
        #expect(Search.findRegex("(unclosed", in: terminal.grid).matches.isEmpty)
    }

    /// A pattern that matches nothing at every position must not spin.
    @Test("zero-length matches do not loop")
    func zeroLengthMatches() {
        let terminal = Self.terminal(["abc"])
        #expect(Search.findRegex("x*", in: terminal.grid).matches.isEmpty)
        #expect(Search.findRegex("^", in: terminal.grid).matches.isEmpty)
    }

    @Test("the match cap bounds the result and keeps the newest")
    func matchCap() {
        let terminal = Self.terminal((0..<50).map { "hit \($0)" })
        let capped = Search.findRegex("hit", in: terminal.grid, maxMatches: 10)
        #expect(capped.matches.count == 10)
        // Newest kept: the last line searched is the most recent one.
        let all = Search.findRegex("hit", in: terminal.grid)
        #expect(capped.matches.last == all.matches.last)
    }

    @Test("cancellation stops the sweep")
    func cancellation() {
        let terminal = Self.terminal((0..<200).map { "hit \($0)" })
        var polls = 0
        let result = Search.findRegex(
            "hit", in: terminal.grid,
            shouldStop: {
                polls += 1
                return polls > 3
            })
        #expect(result.matches.count < 200)
    }

    /// The bound exists because `NSRegularExpression` backtracks and cannot
    /// be given a timeout: on one enormous line the between-lines
    /// cancellation check is never reached. A skipped line is *counted* so
    /// the caller can say the search was incomplete rather than finding
    /// nothing and saying nothing.
    @Test("a line past the length bound is skipped and counted")
    func longLinesAreSkipped() {
        var terminal = Terminal(rows: 4, columns: 200, scrollbackLimit: 2000)
        terminal.feed(Array(String(repeating: "a", count: Search.regexLineLimit + 100).utf8))
        terminal.feed(Array("\r\nshort needle\r\n".utf8))
        let result = Search.findRegex("needle", in: terminal.grid)
        #expect(result.matches.count == 1)
        #expect(result.unsearchedLines == 1)
    }

    /// The budget ending says where to continue, not that the document was
    /// searched: a zero budget reads nothing and reports the newest line as
    /// the resume point, and a resumed sweep finds what the first missed.
    @Test func aTimedOutSweepResumesBelowTheLineItReached() {
        var terminal = Terminal(rows: 4, columns: 40, scrollbackLimit: 1000)
        terminal.feed(Array("needle in the oldest line\r\n".utf8))
        for index in 0..<200 { terminal.feed(Array("filler \(index)\r\n".utf8)) }

        let first = Search.findRegex("needle", in: terminal.grid, timeBudget: .zero)
        #expect(first.matches.isEmpty)
        #expect(first.isIncomplete)
        #expect(first.timedOut)
        let resumeRow = first.resumeRow
        #expect(resumeRow != nil, "a sweep that read nothing says where to resume")

        let continued = Search.findRegex(
            "needle", in: terminal.grid, timeBudget: .seconds(5), from: resumeRow)
        #expect(continued.matches.count == 1)
        #expect(continued.resumeRow == nil)
        #expect(!continued.isIncomplete)
    }

    /// "No Results" is a verdict about the whole document. A sweep that stopped
    /// early is incomplete, and a resumed sweep that reaches the oldest line
    /// over a pattern that matches nothing is complete and empty.
    @Test func anUnfinishedSweepIsNotAVerdictAboutTheWholeDocument() {
        var terminal = Terminal(rows: 4, columns: 40, scrollbackLimit: 1000)
        for index in 0..<200 { terminal.feed(Array("filler \(index)\r\n".utf8)) }

        let first = Search.findRegex("absent", in: terminal.grid, timeBudget: .zero)
        #expect(first.matches.isEmpty)
        #expect(first.isIncomplete)

        let continued = Search.findRegex(
            "absent", in: terminal.grid, timeBudget: .seconds(5), from: first.resumeRow)
        #expect(continued.matches.isEmpty)
        #expect(!continued.isIncomplete, "the whole scrollback was searched")
        #expect(continued.resumeRow == nil)
    }

    /// The issue's scale: 99,000 lines of 80-character log text behind the
    /// only match, in the oldest line. A budget that ends before it says
    /// where to continue, and the resumed sweep finds it.
    @Test func aHundredThousandLineScrollbackFindsItsOldestMatch() throws {
        var terminal = Terminal(rows: 40, columns: 120, scrollbackLimit: 100_000)
        terminal.feed(Array("ERROR oldest match\r\n".utf8))
        let line = Array((String(repeating: "log ", count: 18) + "line\r\n").utf8)
        var batch: [UInt8] = []
        batch.reserveCapacity(line.count * 500)
        for _ in 0..<500 { batch += line }
        for _ in 0..<198 { terminal.feed(batch) }
        #expect(terminal.grid.scrollback.count > 90_000)

        let first = Search.findRegex("ERROR \\w+", in: terminal.grid, timeBudget: .zero)
        #expect(first.matches.isEmpty)
        #expect(first.isIncomplete)
        #expect(first.timedOut && first.unsearchedLines == 0)
        let resume = try #require(first.resumeRow)
        // The final CRLF leaves the cursor on the only empty row.
        #expect(resume == terminal.grid.cursor.row - 1)
        // The same 99,000 lines must finish in one continuation even when
        // instrumentation slows every cell read in the sweep.
        let budget = isRunningUnderSanitizer ? testTimeout(30) : .seconds(30)
        let continued = Search.findRegex(
            "ERROR \\w+", in: terminal.grid, timeBudget: budget, from: resume)
        #expect(!continued.isIncomplete)
        #expect(continued.resumeRow == nil)
        try #require(continued.matches.count == 1)
        #expect(continued.matches.first?.start.row == terminal.grid.documentRowRange.lowerBound)
    }

    /// `from` starts at the logical line whose last row it names, so a
    /// resumed sweep reads the older lines and not the newer ones again.
    @Test func resumingBelowARowReadsOnlyTheOlderLines() {
        var terminal = Terminal(rows: 4, columns: 40, scrollbackLimit: 100)
        terminal.feed(Array("needle old\r\n".utf8))
        for index in 0..<50 { terminal.feed(Array("filler \(index)\r\n".utf8)) }
        terminal.feed(Array("needle new\r\n".utf8))

        let all = Search.findRegex("needle", in: terminal.grid)
        #expect(all.matches.count == 2)
        let olderOnly = Search.findRegex(
            "needle", in: terminal.grid, from: all.matches[1].start.row - 1)
        #expect(olderOnly.matches.count == 1)
        #expect(olderOnly.matches.first == all.matches.first)
    }

    @Test("a bounded downToRow sweep never returns a resumeRow at or below downToRow")
    func downToRowTimeoutDoesNotResumePastBound() {
        var terminal = Terminal(rows: 4, columns: 40, scrollbackLimit: 100)
        for index in 0..<20 { terminal.feed(Array("row \(index)\r\n".utf8)) }
        let newest = terminal.grid.documentRowRange.upperBound - 1
        let bound = newest - 2
        let result = Search.findRegex(
            "row", in: terminal.grid, timeBudget: .zero, from: newest, downToRow: bound)
        #expect(result.resumeRow.map { $0 > bound } ?? true)
    }
}
