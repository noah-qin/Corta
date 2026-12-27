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

extension Search {
    /// A cursor into this particular document. Absolute rows survive output,
    /// while the identity prevents a continuation across a clear or a reflow.
    public struct LineCursor: Sendable, Equatable {
        fileprivate let identity: UUID
        fileprivate let columns: Int
        fileprivate let absoluteRow: Int

        fileprivate init(_ grid: Grid, row: Int) {
            identity = grid.scrollback.contentIdentity
            columns = grid.columns
            absoluteRow = grid.scrollback.totalPushed + row
        }

        fileprivate func row(in grid: Grid) -> Int? {
            guard grid.scrollback.contentIdentity == identity, grid.columns == columns else { return nil }
            let row = absoluteRow - grid.scrollback.totalPushed
            return grid.documentRowRange.contains(row) ? row : nil
        }
    }

    /// The newest occurrence on a matching logical line. Neither a snapshot
    /// nor a substring retaining an entire line can escape in a result.
    public struct LineHit: Sendable, Equatable {
        fileprivate let cursor: LineCursor
        fileprivate let range: SelectionRange
        fileprivate let totalPushed: Int
        fileprivate let lineHash: Int
        public let excerpt: String

        /// One-based document row so identical output in a pane can be distinguished.
        public var rowNumber: Int { totalPushed + range.start.row + 1 }

        /// Check the original line as well as the actual match. A program can
        /// rewrite a progress row in place without changing the history ID.
        public func resolve(_ query: String, in grid: Grid) -> SelectionRange? {
            guard let row = cursor.row(in: grid),
                  let span = Search.boundedSpan(endingAt: row, in: grid),
                  let match = Search.lastMatch(query, endingAt: row, in: grid),
                  match == range.reanchored(from: totalPushed, to: grid.scrollback.totalPushed),
                  Search.fingerprint(grid.logicalLine(firstRow: span.lowerBound, lastRow: row).text) == lineHash
            else { return nil }
            return match
        }
    }

    public struct LinePage: Sendable {
        public fileprivate(set) var hits: [LineHit] = []
        public fileprivate(set) var older: LineCursor?
        public fileprivate(set) var skippedLongLines = false
        public fileprivate(set) var expired = false
        public var skippedAlternate = false

        public init() {}
    }

    public static let pageQueryByteLimit = 512
    public static let pageRowLimit = 100_000
    private static let batchCellLimit = min(16_384, regexLineLimit)
    public static let pageMatchLimit = min(100, defaultMatchLimit)

    /// One result per matching line, newest first. Time and cancellation are
    /// polled even on empty rows and inside overlong chains of wrapped rows.
    /// The caller can discard a cancelled page and keep a timed-out cursor.
    /// Optional output ranges use document rows relative to this snapshot.
    /// A soft-wrapped line must fit wholly inside a single range.
    public static func linePage(
        _ query: String, in grid: Grid, from cursor: LineCursor? = nil,
        limit: Int = pageMatchLimit, within output: [ClosedRange<Int>]? = nil,
        shouldStop: () -> Bool = { false }
    ) -> LinePage {
        var page = LinePage()
        guard !query.isEmpty, query.utf8.count <= pageQueryByteLimit, limit > 0 else { return page }
        var row = grid.rows - 1
        if let cursor {
            guard let start = cursor.row(in: grid) else {
                page.expired = true
                return page
            }
            row = start
        }
        var spans = OutputSpans(output)
        let minimum = max(grid.documentRowRange.lowerBound, row - pageRowLimit + 1)
        while row >= minimum, page.hits.count < min(limit, pageMatchLimit), !shouldStop() {
            guard let floor = spans.advance(row: &row, minimum: minimum) else { break }
            // Once an oversized chain is encountered, skip its continuations
            // without ever joining a partial line or searching a false suffix.
            guard let span = boundedSpan(endingAt: row, in: grid) else {
                page.skippedLongLines = true
                row -= 1
                continue
            }
            if !spans.contains(start: span.lowerBound) {
                row = span.lowerBound - 1
                continue
            }
            let room = min(limit, pageMatchLimit) - page.hits.count
            if span.lowerBound == row {
                let first = batchStart(in: grid, endingAt: row, floor: floor)
                row = scanBatch(query, in: grid, rows: first...row, room: room, into: &page)
            } else {
                if let match = lastMatch(query, endingAt: row, in: grid) {
                    let line = grid.logicalLine(firstRow: span.lowerBound, lastRow: row)
                    page.hits.append(hit(match, on: line, in: grid))
                }
                row = span.lowerBound - 1
            }
        }
        if spans.advance(row: &row, minimum: grid.documentRowRange.lowerBound) != nil,
           grid.documentRowRange.contains(row) {
            page.older = LineCursor(grid, row: row)
        }
        return page
    }

    private static func scanBatch(
        _ query: String, in grid: Grid, rows: ClosedRange<Int>, room: Int, into page: inout LinePage
    ) -> Int {
        let matches = find(query, in: grid, maxMatches: room, from: rows.upperBound, downToRow: rows.lowerBound)
        var previous: Int?
        for match in matches.reversed() where previous != match.start.row {
            previous = match.start.row
            let line = grid.logicalLine(firstRow: match.start.row, lastRow: match.start.row)
            page.hits.append(hit(match, on: line, in: grid))
        }
        // A dense line can fill the raw match limit by itself. Resume
        // immediately before the oldest row actually seen in that case.
        return (matches.count == room ? previous ?? rows.lowerBound : rows.lowerBound) - 1
    }

    private struct OutputSpans {
        private var pending: [ClosedRange<Int>]?

        init(_ ranges: [ClosedRange<Int>]?) {
            pending = ranges?.sorted { $0.lowerBound < $1.lowerBound }
        }

        mutating func advance(row: inout Int, minimum: Int) -> Int? {
            if pending == nil { return minimum }
            while let next = pending?.last, next.lowerBound > row { pending?.removeLast() }
            guard let next = pending?.last else { return nil }
            row = min(row, next.upperBound)
            return row < minimum ? nil : max(next.lowerBound, minimum)
        }

        func contains(start: Int) -> Bool {
            start >= (pending?.last?.lowerBound ?? .min)
        }
    }

    private static func hit(_ match: SelectionRange, on line: LogicalLine, in grid: Grid) -> LineHit {
        LineHit(cursor: LineCursor(grid, row: line.lastRow), range: match, totalPushed: grid.scrollback.totalPushed,
                lineHash: fingerprint(line.text), excerpt: excerpt(line, at: match.start))
    }

    /// FNV-1a over UTF-8. `String.hashValue` is seeded per process and is
    /// the wrong identity for a hit that must survive only as a rewrite check.
    private static func fingerprint(_ text: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(truncatingIfNeeded: hash)
    }

    /// Feed adjacent single-row lines to one matcher, sharing its query
    /// preprocessing, scratch space and scrollback reader. Never cut a wrap.
    private static func batchStart(in grid: Grid, endingAt row: Int, floor: Int) -> Int {
        let count = min(256, batchCellLimit / max(1, grid.columns))
        let limit = max(floor, row - count + 1)
        var first = row
        while first > limit, !grid.isDocumentLineWrapped(first - 2) { first -= 1 }
        return first
    }

    /// Bound the work between polls, including when resolving a hit on click.
    /// Ordinary Find's matcher still owns soft wraps, Unicode and case folding.
    private static func boundedSpan(endingAt row: Int, in grid: Grid) -> ClosedRange<Int>? {
        guard row == grid.rows - 1 || !grid.isDocumentLineWrapped(row) else { return nil }
        let rows = min(1_024, batchCellLimit / max(1, grid.columns))
        let span = grid.logicalLineScan(containing: row, maximumRows: rows)
        return span.complete && span.rows.upperBound == row ? span.rows : nil
    }

    private static func lastMatch(_ query: String, endingAt row: Int, in grid: Grid) -> SelectionRange? {
        guard !query.isEmpty, query.utf8.count <= pageQueryByteLimit else { return nil }
        return find(query, in: grid, maxMatches: 1, from: row, downToRow: row).first
    }

    private static func excerpt(_ line: LogicalLine, at start: SelectionPoint) -> String {
        var index = 0
        while let cell = line.position(at: index), (cell.row, cell.column) < (start.row, start.column) {
            index += 1
        }
        var offset = max(0, index - 20)
        // Keep the match in view when the leading context would crowd a
        // long query out of the 256-byte excerpt.
        if index - offset > 0 {
            let matchBytes = line.text.dropFirst(index).utf8.prefix(256).count
            if matchBytes == 256 { offset = index }
        }
        var result = offset == 0 ? "" : "…"
        // Limit scalars, too: a grapheme can contain many combining marks.
        for scalar in line.text.dropFirst(offset).unicodeScalars {
            if result.utf8.count + scalar.utf8.count > 256 {
                result += "…"
                break
            }
            let properties = scalar.properties
            if properties.isBidiControl || properties.generalCategory == .control
                || properties.generalCategory == .lineSeparator || properties.generalCategory == .paragraphSeparator
            {
                result += " "
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}
