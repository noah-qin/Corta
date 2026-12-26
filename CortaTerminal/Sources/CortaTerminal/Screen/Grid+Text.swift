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

/// Logical lines — rows joined by `wrapped` (D03) — so search and link
/// detection find a match across a soft wrap without knowing how rows are
/// stored. Row numbering matches `Selection.swift` (negative is scrollback).
public struct LogicalLine: Sendable {
    public let firstRow: Int

    public let lastRow: Int

    public let text: String

    /// The cell each character came from; use `position(at:)`.
    private let positions: [(row: Int, column: Int)]

    fileprivate init(firstRow: Int, lastRow: Int, text: String, positions: [(row: Int, column: Int)]) {
        self.firstRow = firstRow
        self.lastRow = lastRow
        self.text = text
        self.positions = positions
    }

    public func position(at offset: Int) -> (row: Int, column: Int)? {
        guard offset >= 0, offset < positions.count else { return nil }
        return positions[offset]
    }
}

extension Grid {
    public var documentRowRange: Range<Int> {
        (-scrollback.count)..<rows
    }

    /// Out-of-range rows read as empty.
    public func documentLine(_ row: Int) -> Line {
        if row < 0 {
            let index = scrollback.count + row
            guard index >= 0, index < scrollback.count else { return Line() }
            return scrollback[index]
        }
        guard row >= 0, row < rows else { return Line() }
        return line(row)
    }

    /// Lazy: the scrollback is never materialized.
    public func logicalLines() -> LogicalLineSequence {
        LogicalLineSequence(grid: self)
    }

    /// Newest first, so a capped search keeps the recent matches.
    public func reversedLogicalLines() -> ReversedLogicalLineSequence {
        ReversedLogicalLineSequence(grid: self, startRow: nil)
    }

    /// Newest first from the logical line whose last row is `lastRow` down —
    /// where a regex sweep that ran out of time resumes. `lastRow` must be a
    /// logical line's last row (a span's), not one inside a wrap chain.
    func reversedLogicalLines(startingAtLastRow lastRow: Int) -> ReversedLogicalLineSequence {
        ReversedLogicalLineSequence(grid: self, startRow: lastRow)
    }

    /// Spans only: a caller that can answer from the cells (`Search.find`'s
    /// ASCII path) pays for a `LogicalLine` only where it must.
    func reversedLogicalLineSpans(from lastRow: Int? = nil, downToRow: Int? = nil)
        -> ReversedLogicalLineSpanSequence
    {
        ReversedLogicalLineSpanSequence(grid: self, startRow: lastRow, endRow: downToRow)
    }

    /// The first logical line that can change when the live screen is rewritten.
    public var firstLiveLogicalRow: Int {
        var row = 0
        while isDocumentLineWrapped(row - 1) { row -= 1 }
        return row
    }

    /// Last row in the oldest retained logical line, for a sweep after eviction.
    public var oldestLogicalLineEnd: Int {
        var row = documentRowRange.lowerBound
        while row < rows - 1, isDocumentLineWrapped(row) { row += 1 }
        return row
    }

    /// One logical line as ASCII bytes, with the grid row and column each
    /// byte came from. Kept across a sweep, so a search allocates once.
    struct ASCIILine {
        var text = ContiguousArray<UInt8>()
        var rows = ContiguousArray<Int32>()
        var columns = ContiguousArray<Int32>()

        mutating func removeAll() {
            text.removeAll(keepingCapacity: true)
            rows.removeAll(keepingCapacity: true)
            columns.removeAll(keepingCapacity: true)
        }

        @inline(__always)
        mutating func append(_ byte: UInt8, row: Int32, column: Int32) {
            text.append(byte)
            rows.append(row)
            columns.append(column)
        }

        /// Drops the blanks a row ends in, back to `start`.
        mutating func trimTrailingBlanks(after start: Int) {
            while text.count > start, text.last == 0x20 {
                text.removeLast()
                rows.removeLast()
                columns.removeLast()
            }
        }
    }

    /// The chain as ASCII bytes plus each byte's position, into the caller's
    /// buffers (replaced, not appended) so a sweep allocates once. `false` at the
    /// first cell ASCII cannot hold; the caller then falls back. Trims like
    /// `joinedLogicalLine`. The span must already be one wrap chain — unchecked.
    func fillWithASCIILogicalLine(
        firstRow: Int, lastRow: Int, into line: inout ASCIILine,
        historyReader: inout Scrollback.ASCIIReader,
        nonASCIIIsOpaque: (UInt32) -> Bool = { _ in false }
    ) -> Bool {
        line.removeAll()
        var row = firstRow
        while row <= lastRow {
            let rowStart = line.text.count
            if row < 0 {
                guard scrollback.appendASCIIRow(
                    at: scrollback.count + row, documentRow: row, into: &line, reader: &historyReader,
                    nonASCIIIsOpaque: nonASCIIIsOpaque)
                else { return false }
                if row == lastRow || !scrollback.isWrapped(at: scrollback.count + row) {
                    line.trimTrailingBlanks(after: rowStart)
                }
                row += 1
                continue
            }
            let currentLine = documentLine(row)
            var column = 0
            while column < currentLine.textCount {
                let cell = currentLine[column]
                defer { column += 1 }
                // Parity with `joinedLogicalLine`: reflow can leave a lone spacer.
                if cell.attributes.contains(.wideSpacer) { continue }
                // A field test, not a lookup — the per-cell cost must stay here.
                guard cell.grapheme.isNone else { return false }
                let byte: UInt8
                if cell.scalar < 0x80 {
                    byte = UInt8(truncatingIfNeeded: cell.scalar)
                } else {
                    guard nonASCIIIsOpaque(cell.scalar) else { return false }
                    // A nonmatching separator preserves positions and prevents
                    // an ASCII query from spanning an intervening Unicode cell.
                    byte = 0x80
                }
                line.append(byte, row: Int32(row), column: Int32(column))
            }
            if row == lastRow || !currentLine.wrapped {
                line.trimTrailingBlanks(after: rowStart)
            }
            row += 1
        }
        return true
    }

    /// True when the history rows `firstRow...lastRow` (all of them in history)
    /// provably lack one of the ideographs a search needs: no row holds a grapheme
    /// cluster or a compatibility ideograph (which is canonically equivalent to a
    /// unified one the query may name), and none of their scalars is `required`.
    /// False means "cannot tell", never "has it".
    func historyLacksRequiredScalar(
        _ required: [UInt32], firstRow: Int, lastRow: Int, reader: inout Scrollback.ASCIIReader
    ) -> Bool {
        guard lastRow < 0 else { return false }
        // Inspect the index before materialising any cell positions. A
        // non-ASCII query without ideographs only excludes all-ASCII rows.
        if firstRow == lastRow {
            guard let scalars = scrollback.nonASCIIScalars(at: scrollback.count + firstRow, reader: &reader)
            else { return false }
            return Self.canSkip(scalars, requiring: required)
        }
        var missing = required
        for row in firstRow...lastRow {
            guard let scalars = scrollback.nonASCIIScalars(at: scrollback.count + row, reader: &reader) else {
                return false
            }
            if required.isEmpty, !scalars.isEmpty { return false }
            for scalar in scalars {
                if Self.isCompatibilityIdeograph(scalar) { return false }
                if let hit = missing.firstIndex(of: scalar) { missing.remove(at: hit) }
            }
        }
        return required.isEmpty || !missing.isEmpty
    }

    private static func canSkip(_ scalars: [UInt32], requiring required: [UInt32]) -> Bool {
        if scalars.isEmpty { return true }
        guard !required.isEmpty, !scalars.contains(where: isCompatibilityIdeograph) else { return false }
        return !required.allSatisfy(scalars.contains)
    }

    private static func isCompatibilityIdeograph(_ scalar: UInt32) -> Bool {
        (0xF900...0xFAFF).contains(scalar) || (0x2F800...0x2FA1F).contains(scalar)
    }

    public func logicalLine(containing row: Int) -> LogicalLine {
        let span = logicalLineRowSpan(containing: row)
        return joinedLogicalLine(firstRow: span.first, lastRow: span.last)
    }

    /// For a caller that already has the span. Internal: it carries the
    /// unchecked one-chain precondition; `logicalLine(containing:)` is public.
    func logicalLine(firstRow: Int, lastRow: Int) -> LogicalLine {
        joinedLogicalLine(firstRow: firstRow, lastRow: lastRow)
    }

    /// Lets a per-mouse-move caller skip the join for chains over budget.
    /// Reads only each row's wrap flag: a 2 MB single-line file is one chain
    /// through the whole scrollback, and copying every row out on each mouse
    /// move made hovering it stutter.
    func logicalLineRowSpan(containing row: Int) -> (first: Int, last: Int) {
        var top = row
        while isDocumentLineWrapped(top - 1) { top -= 1 }
        var bottom = row
        while isDocumentLineWrapped(bottom), bottom < rows - 1 { bottom += 1 }
        return (top, bottom)
    }

    /// Stops as soon as the chain exceeds the caller's scan budget.
    /// A partial range still belongs to the oversized chain, so callers
    /// can cache a miss for every visited row.
    func logicalLineScan(containing row: Int, maximumRows: Int) -> (rows: ClosedRange<Int>, complete: Bool) {
        guard maximumRows > 0 else { return (row...row, false) }
        var remaining = maximumRows - 1
        var top = row
        while isDocumentLineWrapped(top - 1) {
            guard remaining > 0 else { return (top...row, false) }
            remaining -= 1
            top -= 1
        }
        var bottom = row
        while bottom < rows - 1, isDocumentLineWrapped(bottom) {
            guard remaining > 0 else { return (top...bottom, false) }
            remaining -= 1
            bottom += 1
        }
        return (top...bottom, true)
    }

    /// `documentLine(row).wrapped`, without the copy.
    func isDocumentLineWrapped(_ row: Int) -> Bool {
        if row < 0 { return scrollback.isWrapped(at: scrollback.count + row) }
        guard row < rows else { return false }
        return lines[row].wrapped
    }

    /// Not re-joined: accessibility reads by screen line, as a person reading
    /// the screen aloud does.
    public func rowText(_ row: Int) -> String {
        joinedLogicalLine(firstRow: row, lastRow: row).text
    }

    /// Wide characters, combining sequences and trimmed blanks mean columns
    /// and character offsets do not line up by themselves.
    public func rowTextWithColumns(_ row: Int) -> (text: String, columns: [Int]) {
        let line = joinedLogicalLine(firstRow: row, lastRow: row)
        var columns: [Int] = []
        columns.reserveCapacity(line.text.count)
        for offset in 0..<line.text.count {
            columns.append(line.position(at: offset)?.column ?? offset)
        }
        return (line.text, columns)
    }

    fileprivate func joinedLogicalLine(firstRow: Int, lastRow: Int) -> LogicalLine {
        var text = ""
        var positions: [(row: Int, column: Int)] = []
        var row = firstRow
        while row <= lastRow {
            let currentLine = documentLine(row)
            var rowText = ""
            // Each scalar's cell; a character takes its first scalar's.
            var scalarColumns: [Int] = []
            var column = 0
            while column < currentLine.textCount {
                let cell = currentLine[column]
                defer { column += 1 }
                if cell.attributes.contains(.wideSpacer) { continue }
                if let cluster = graphemes.scalars(for: cell.grapheme) {
                    for scalar in cluster {
                        if let scalar = Unicode.Scalar(scalar) {
                            rowText.unicodeScalars.append(scalar)
                            scalarColumns.append(column)
                        }
                    }
                } else if let scalar = Unicode.Scalar(cell.scalar) {
                    rowText.unicodeScalars.append(scalar)
                    scalarColumns.append(column)
                }
            }
            // One pass once the row is built. Counting the string at every
            // cluster made a row of combining marks quadratic — on the main
            // thread, per hover — and a character that joined two cells got
            // a position from each, shifting every one after it.
            var rowPositions: [(row: Int, column: Int)] = []
            rowPositions.reserveCapacity(scalarColumns.count)
            var scalarOffset = 0
            for character in rowText {
                rowPositions.append((row, scalarColumns[scalarOffset]))
                scalarOffset += character.unicodeScalars.count
            }
            let continuesToNext = row != lastRow && currentLine.wrapped
            if !continuesToNext {
                while rowText.last == " " {
                    rowText.removeLast()
                    rowPositions.removeLast()
                }
            }
            text += rowText
            positions.append(contentsOf: rowPositions)
            row += 1
        }
        return LogicalLine(firstRow: firstRow, lastRow: lastRow, text: text, positions: positions)
    }
}

/// Holds one chain's rows at a time.
public struct LogicalLineSequence: Sequence {
    private let grid: Grid

    fileprivate init(grid: Grid) {
        self.grid = grid
    }

    public func makeIterator() -> Iterator {
        Iterator(grid: grid, nextRow: grid.documentRowRange.lowerBound)
    }

    public struct Iterator: IteratorProtocol {
        private let grid: Grid
        private var nextRow: Int
        private let end: Int

        fileprivate init(grid: Grid, nextRow: Int) {
            self.grid = grid
            self.nextRow = nextRow
            self.end = grid.rows
        }

        public mutating func next() -> LogicalLine? {
            guard nextRow < end else { return nil }
            let first = nextRow
            var last = first
            while grid.documentLine(last).wrapped, last < end - 1 { last += 1 }
            nextRow = last + 1
            return grid.joinedLogicalLine(firstRow: first, lastRow: last)
        }
    }
}

public struct ReversedLogicalLineSequence: Sequence {
    private let grid: Grid
    private let startRow: Int?

    fileprivate init(grid: Grid, startRow: Int?) {
        self.grid = grid
        self.startRow = startRow
    }

    public func makeIterator() -> Iterator {
        Iterator(grid: grid, startRow: startRow)
    }

    public struct Iterator: IteratorProtocol {
        private let grid: Grid
        /// Built on the span walk, so a fix to chain-finding cannot miss one.
        private var spans: ReversedLogicalLineSpanSequence.Iterator

        fileprivate init(grid: Grid, startRow: Int?) {
            self.grid = grid
            self.spans = ReversedLogicalLineSpanSequence(grid: grid, startRow: startRow)
                .makeIterator()
        }

        public mutating func next() -> LogicalLine? {
            guard let span = spans.next() else { return nil }
            return grid.joinedLogicalLine(firstRow: span.firstRow, lastRow: span.lastRow)
        }
    }
}

struct LogicalLineSpan: Sendable, Equatable {
    let firstRow: Int
    let lastRow: Int
}

struct ReversedLogicalLineSpanSequence: Sequence {
    private let grid: Grid
    private let startRow: Int?
    private let endRow: Int?

    fileprivate init(grid: Grid, startRow: Int?, endRow: Int? = nil) {
        self.grid = grid
        self.startRow = startRow
        self.endRow = endRow
    }

    func makeIterator() -> Iterator {
        Iterator(grid: grid, startRow: startRow, endRow: endRow)
    }

    struct Iterator: IteratorProtocol {
        private let grid: Grid
        private var nextRow: Int
        private let lowerBound: Int

        fileprivate init(grid: Grid, startRow: Int?, endRow: Int?) {
            self.grid = grid
            self.nextRow = Swift.min(startRow ?? grid.rows - 1, grid.rows - 1)
            self.lowerBound = Swift.max(endRow ?? Int.min, grid.documentRowRange.lowerBound)
        }

        mutating func next() -> LogicalLineSpan? {
            guard nextRow >= lowerBound else { return nil }
            let last = nextRow
            var first = last
            while grid.isDocumentLineWrapped(first - 1) { first -= 1 }
            nextRow = first - 1
            return LogicalLineSpan(firstRow: first, lastRow: last)
        }
    }
}
