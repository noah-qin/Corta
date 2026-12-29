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

/// URL detection over logical lines: the scheme allowlist, prose
/// punctuation trimming, soft-wrap joining and hit-testing by cell.
@Suite("LinkDetection")
struct LinkDetectionTests {
    @Test func rowBudgetAppliesAcrossBothSidesOfTheHoveredRow() {
        let terminal = terminal(columns: 10, feeding: String(repeating: "x", count: 22))
        let grid = terminal.grid
        let partial = grid.logicalLineScan(containing: 1, maximumRows: 2)
        #expect(!partial.complete)
        #expect(partial.rows == 0...1)
        let complete = grid.logicalLineScan(containing: 1, maximumRows: 3)
        #expect(complete.complete)
        #expect(complete.rows == 0...2)
    }

    @Test("unrelated output does not change the hovered line's content key")
    func contentKeyIgnoresUnrelatedOutput() {
        var terminal = Terminal(rows: 8, columns: 40, scrollbackLimit: 100)
        terminal.feed(Array("https://example.com/a\r\nsecond\r\n".utf8))
        let key = LinkDetection.LineContentKey.containing(0, in: terminal.grid)
        #expect(key.covers(0, in: terminal.grid))
        terminal.feed(Array("more output on a later row\r\n".utf8))
        #expect(key.covers(0, in: terminal.grid))
        #expect(LinkDetection.LineContentKey.containing(0, in: terminal.grid) == key)
        terminal.feed(Array("\u{1B}[1;1Hchanged.example".utf8))
        #expect(!key.covers(0, in: terminal.grid))
    }

    @Test("a scrollback line's key follows that line, not the document index")
    func contentKeyTracksHistoryByAbsoluteRow() {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 50)
        terminal.feed(Array(String(repeating: "old\r\n", count: 8).utf8))
        let grid = terminal.grid
        let historyRow = -2
        let key = LinkDetection.LineContentKey.containing(historyRow, in: grid)
        #expect(key.rows == historyRow...historyRow)
        #expect(key.covers(historyRow, in: grid))
        // The same document index after another push is a different line.
        terminal.feed(Array("new line arrives\r\n".utf8))
        #expect(!key.covers(historyRow, in: terminal.grid))
    }

    @Test("large unmatched bracket suffix is trimmed in one pass")
    func hostileBracketSuffix() {
        var terminal = Terminal(rows: 900, columns: 120)
        terminal.feed(Array(("https://x.y/a" + String(repeating: ")]}", count: 25_000)).utf8))
        #expect(LinkDetection.link(at: SelectionPoint(row: 0, column: 2), in: terminal.grid)?.url
            == "https://x.y/a")
    }

    @Test("balanced delimiters and final Unicode graphemes survive")
    func unicodeAndMixedDelimiters() {
        for text in ["https://x.y/(a)[b]{c}", "https://x.y/世界", "https://x.y/🎉", "https://x.y/e\u{301}"] {
            let terminal = self.terminal(feeding: text)
            #expect(LinkDetection.link(at: SelectionPoint(row: 0, column: 2), in: terminal.grid)?.url == text)
        }
    }
    private func terminal(columns: Int = 40, feeding text: String) -> Terminal {
        var terminal = Terminal(rows: 5, columns: columns)
        terminal.feed(Array(text.utf8))
        return terminal
    }

    @Test("an https URL is found with its exact span")
    func plainURL() {
        let terminal = self.terminal(feeding: "see https://example.com/x now")
        let grid = terminal.grid
        let link = LinkDetection.link(at: SelectionPoint(row: 0, column: 10), in: grid)
        #expect(link?.url == "https://example.com/x")
        #expect(link?.range.start == SelectionPoint(row: 0, column: 4))
        #expect(link?.range.end == SelectionPoint(row: 0, column: 4 + 21 - 1))
    }

    @Test("only http, https and mailto can match")
    func schemeAllowlist() {
        let terminal = self.terminal(feeding: "file:///etc/passwd and ftp://x.y")
        let grid = terminal.grid
        // file:// at column 0, ftp:// at column 25 — neither may detect.
        #expect(LinkDetection.link(at: SelectionPoint(row: 0, column: 2), in: grid) == nil)
        #expect(LinkDetection.link(at: SelectionPoint(row: 0, column: 27), in: grid) == nil)

        let mail = self.terminal(feeding: "mailto:a@b.c")
        #expect(
            LinkDetection.link(at: SelectionPoint(row: 0, column: 3), in: mail.grid)?.url
                == "mailto:a@b.c")
    }

    @Test("sentence punctuation is not part of the URL")
    func trailingPunctuation() {
        let terminal = self.terminal(feeding: "see https://example.com/a.")
        #expect(
            LinkDetection.link(at: SelectionPoint(row: 0, column: 5), in: terminal.grid)?.url
                == "https://example.com/a")
    }

    @Test("an unbalanced closing paren is prose, a balanced one is content")
    func parenBalance() {
        let prose = self.terminal(feeding: "(see https://example.com/a)")
        #expect(
            LinkDetection.link(at: SelectionPoint(row: 0, column: 6), in: prose.grid)?.url
                == "https://example.com/a")
        let wiki = self.terminal(feeding: "https://x.y/Foo_(bar)")
        #expect(
            LinkDetection.link(at: SelectionPoint(row: 0, column: 2), in: wiki.grid)?.url
                == "https://x.y/Foo_(bar)")
    }

    @Test("a URL split by a soft wrap is found whole")
    func softWrappedURL() {
        // The URL starts at column 32 of 40 and wraps mid-token.
        let terminal = self.terminal(feeding: String(repeating: "x", count: 32) + "https://example.com/long")
        let grid = terminal.grid
        let link = LinkDetection.link(at: SelectionPoint(row: 1, column: 3), in: grid)
        #expect(link?.url == "https://example.com/long")
        #expect(link?.range.start == SelectionPoint(row: 0, column: 32))
        #expect(link?.range.end == SelectionPoint(row: 1, column: 32 + 24 - 40 - 1))
    }

    @Test("a click outside any URL finds nothing")
    func misses() {
        let terminal = self.terminal(feeding: "see https://example.com now")
        #expect(LinkDetection.link(at: SelectionPoint(row: 0, column: 0), in: terminal.grid) == nil)
        #expect(LinkDetection.link(at: SelectionPoint(row: 1, column: 0), in: terminal.grid) == nil)
    }

    // The hover path is bounded: pattern detection skips logical
    // lines past `maxPatternScanCells`.

    /// One wrapped line of ~120k cells — past the cap — with a URL in the
    /// middle of it. The screen is tall enough that nothing scrolls, so a
    /// cell's document row is its flat offset ÷ 120: the URL starts at
    /// cell 60_000, i.e. row 500.
    private func hugeLineTerminal(feeding payload: String) -> Terminal {
        var terminal = Terminal(rows: 1_100, columns: 120)
        terminal.feed(Array(payload.utf8))
        return terminal
    }

    @Test("a logical line past the scan cap detects no pattern links")
    func beyondCapDetectsNothing() {
        let terminal = hugeLineTerminal(
            feeding: String(repeating: "x", count: 60_000) + "https://example.com/"
                + String(repeating: "y", count: 60_000))
        // Inside the URL run — no link, because the whole chain is skipped.
        #expect(
            LinkDetection.link(at: SelectionPoint(row: 500, column: 5), in: terminal.grid) == nil)
    }

    @Test("an OSC 8 hyperlink past the scan cap still resolves")
    func explicitLinkSurvivesTheCap() {
        let terminal = hugeLineTerminal(
            feeding: String(repeating: "x", count: 60_000)
                + "\u{1B}]8;;https://example.com\u{1B}\\click\u{1B}]8;;\u{1B}\\"
                + String(repeating: "y", count: 60_000))
        let link = LinkDetection.link(at: SelectionPoint(row: 500, column: 1), in: terminal.grid)
        #expect(link?.url == "https://example.com")
    }
}

/// `path:line:column` in output. The shape a *tool* emits, which is
/// what makes a match mean something; a bare path is deliberately not
/// detected, because ordinary prose is full of things that look like one.
@Suite struct FileReferenceDetectionTests {
    private static func line(_ text: String, columns: Int = 200) -> LogicalLine {
        var terminal = Terminal(rows: 4, columns: columns, scrollbackLimit: 10)
        terminal.feed(Array(text.utf8))
        return terminal.grid.logicalLine(containing: 0)
    }

    @Test("the shapes tools actually emit")
    func realWorldShapes() {
        struct Case {
            var text: String, path: String, number: Int, column: Int?
            init(_ text: String, _ path: String, _ number: Int, _ column: Int?) {
                self.text = text; self.path = path; self.number = number; self.column = column
            }
        }
        let cases = [
            Case("src/main.rs:42:17: error: no", "src/main.rs", 42, 17),
            Case("Corta/TerminalPaneViewController.swift:1209", "Corta/TerminalPaneViewController.swift", 1209, nil),
            Case("/usr/include/stdio.h:100:", "/usr/include/stdio.h", 100, nil),
            Case("./build.sh:7: syntax", "./build.sh", 7, nil),
            Case("~/notes.md:3", "~/notes.md", 3, nil),
            Case("Makefile:12: warning", "Makefile", 12, nil),
        ]
        for item in cases {
            let found = FileReferenceDetection.references(in: Self.line(item.text))
            #expect(found.count == 1, "\(item.text)")
            #expect(found.first?.path == item.path, "\(item.text)")
            #expect(found.first?.line == item.number, "\(item.text)")
            #expect(found.first?.column == item.column, "\(item.text)")
        }
    }

    /// A bare path is not a reference. Underlining a third of every sentence
    /// teaches the user to ignore underlines.
    @Test("a path without a line number is not a reference")
    func barePathsAreNotDetected() {
        for text in ["see src/main.rs for", "and/or", "n/a", "TODO/FIXME", "/usr/local/bin"] {
            #expect(FileReferenceDetection.references(in: Self.line(text)).isEmpty, "\(text)")
        }
    }

    /// A version number is digits and dots with a colon after it, and is not
    /// a file.
    @Test("a version number is not a reference")
    func versionNumbers() {
        #expect(FileReferenceDetection.references(in: Self.line("1.2.3:4")).isEmpty)
    }

    /// URLs belong to the other detector. Two detectors claiming one span
    /// would be a coin toss, so this one does not start inside a URL.
    @Test("a URL is not mistaken for a file reference")
    func urlsAreNotReferences() {
        let found = FileReferenceDetection.references(in: Self.line("https://example.com/a.rs:12"))
        #expect(found.isEmpty)
    }

    @Test("several references on one line are all found")
    func multiplePerLine() {
        let found = FileReferenceDetection.references(in: Self.line("a/b.c:1 and d/e.f:2:3"))
        #expect(found.count == 2)
        #expect(found.first?.path == "a/b.c")
        #expect(found.last?.column == 3)
    }

    @Test("the span covers the whole reference")
    func spanCoversTheMatch() throws {
        let found = FileReferenceDetection.references(in: Self.line("x src/a.rs:9:2 y"))
        let reference = try #require(found.first)
        #expect(reference.range.start.column == 2)
        #expect(reference.range.end.column == 2 + "src/a.rs:9:2".count - 1)
    }

    /// A line number of zero is not a line, and a nine-digit cap keeps a
    /// pathological run of digits from being parsed at all.
    @Test("implausible line numbers are refused")
    func implausibleNumbers() {
        #expect(FileReferenceDetection.references(in: Self.line("a.rs:0")).isEmpty)
        #expect(
            FileReferenceDetection.references(in: Self.line("a.rs:12345678901234567890")).isEmpty)
    }

    // MARK: - File references

    @Test("a 100,000-cell token with no colon is scanned in linear time")
    func longTokenWithoutColonIsLinear() {
        var terminal = Terminal(rows: 50, columns: 200, scrollbackLimit: 1_000)
        terminal.feed(Array(String(repeating: "a", count: 99_800).utf8))
        let grid = terminal.grid
        let start = SuspendingClock.now
        let found = FileReferenceDetection.reference(
            at: SelectionPoint(row: grid.cursor.row, column: 5), in: grid)
        let elapsed = SuspendingClock.now - start
        #expect(found == nil)
        // Quadratic, this took 54 s; linear, a few milliseconds.
        #expect(elapsed < .seconds(1), "took \(elapsed)")
    }

    @Test("a line of 25,000 references converts their offsets in linear time")
    func manyMatchesAreLinear() throws {
        var terminal = Terminal(rows: 50, columns: 200, scrollbackLimit: 1_000)
        terminal.feed(Array(String(repeating: "a:1 ", count: 24_950).utf8))
        let grid = terminal.grid
        let point = SelectionPoint(row: grid.cursor.row, column: 5)
        let start = SuspendingClock.now
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let found = FileReferenceDetection.reference(at: point, in: grid)
        let cpu = Duration.nanoseconds(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart)
        let elapsed = SuspendingClock.now - start
        // Counting from the start per match took 7 s. Keep the one-second
        // CPU limit even under instrumentation, where parallel suites can
        // deschedule this thread for longer than the whole scan.
        #expect(cpu < .seconds(1), "used \(cpu) of CPU time")
        let budget = isRunningUnderSanitizer ? testTimeout(1) : .seconds(1)
        #expect(elapsed < budget, "took \(elapsed)")
        let hit = try #require(found)
        #expect(hit.path == "a" && hit.line == 1)
        #expect(hit.range.start == SelectionPoint(row: point.row, column: 4))
        #expect(hit.range.end == SelectionPoint(row: point.row, column: 6))
    }

    @Test("dense Unicode references retain correct cell positions in linear time")
    func denseUnicodeReferences() throws {
        let token = "(界.swift:12:3) "
        let text = String(repeating: token, count: 4_000)
        // Keep a whole number of wide-character tokens on each row.
        var terminal = Terminal(rows: 50, columns: (token.count + 1) * 14, scrollbackLimit: 1_000)
        terminal.feed(Array(text.utf8))
        let line = terminal.grid.logicalLine(containing: terminal.grid.cursor.row)
        let start = SuspendingClock.now
        let found = FileReferenceDetection.references(in: line)
        #expect(SuspendingClock.now - start < .seconds(1))
        #expect(found.count == 4_000)
        for index in [0, 1, 3_999] {
            let reference = try #require(found.indices.contains(index) ? found[index] : nil)
            #expect(reference.path == "界.swift")
            #expect(reference.line == 12 && reference.column == 3)
            #expect(reference.range.start == SelectionPoint(
                row: line.firstRow + index / 14, column: 1 + (index % 14) * (token.count + 1)))
        }
        let combined = FileReferenceDetection.references(in: Self.line("界 e\u{0301}.swift:2"))
        #expect(combined.first?.path == "e\u{0301}.swift")
        #expect(combined.first?.range.start.column == 3)
    }

    @Test("the linear pattern finds exactly what the quadratic one did")
    func linearPatternMatchesTheOldOne() throws {
        // The pattern the possessive one replaced, kept to prove the two agree.
        let quadraticPattern = try NSRegularExpression(
            pattern: #"(?<![^\s(\[<'"])([~./]?[\w.+\-/]*[\w.+\-]+):(\d{1,9})(?!\d)(?::(\d{1,9})(?!\d))?"#)
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("ab./~-+_:19 (\"'<[x")
        var samples = [
            "src/main.swift:12", "./a/b.rs:3:4", "/:1", "~:2", "a/:3", ".:4", "~/x:5", "(f.c:6)", "u+v-w:7:8", "x//y:9",
        ]
        for _ in 0..<2_000 {
            samples.append(String((0..<Int.random(in: 1...24, using: &generator)).map { _ in
                alphabet.randomElement(using: &generator)!
            }))
        }
        for text in samples {
            let nsText = text as NSString
            // Group 1, through the same filters `references(in:)` applies.
            let expected = quadraticPattern.matches(
                in: text, range: NSRange(location: 0, length: nsText.length)
            ).compactMap { match -> String? in
                let path = nsText.substring(with: match.range(at: 1))
                guard let line = Int(nsText.substring(with: match.range(at: 2))), line > 0,
                    path.contains(where: { $0.isLetter || $0 == "/" || $0 == "~" || $0 == "_" })
                else { return nil }
                return path
            }
            let found = FileReferenceDetection.references(in: Self.line(text)).map(\.path)
            #expect(found == expected, "\(text)")
        }
    }
}
