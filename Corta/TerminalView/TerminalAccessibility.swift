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

import AppKit
import CortaTerminal

/// A flattened copy of what a pane shows, indexed for AppKit's
/// accessibility questions in both directions (offset ↔ cell).
///
/// A snapshot, because VoiceOver asks a dozen questions per step: one copy
/// answers them consistently, never half-way through a parse batch.
/// The viewport only, at the current `scrollOffset`: an assistive
/// technology's text area is what is on screen, and history is reached by
/// scrolling, as for a sighted user.
struct TerminalAccessibilitySnapshot {
    let text: String
    /// The UTF-16 offset where each visible row begins, blank rows included.
    let lineStarts: [Int]
    /// Grid geometry, spoken in the element's help.
    let rows: Int
    let columns: Int
    let cursorRow: Int
    let cursorColumn: Int
    /// The insertion point.
    let cursorOffset: Int
    /// The selection clipped to the viewport; empty at the insertion point
    /// when none.
    let selectedRange: NSRange
    /// Rectangular selections have one range per visible row. Never expose
    /// the unselected intervening text as part of the selection.
    let selectedRanges: [NSRange]
    /// Document row `r` is visible row `r + scrollOffset`.
    let scrollOffset: Int
    /// `Grid.Scrollback.totalPushed` when the snapshot was taken. Document
    /// rows are anchored to this screen boundary, so a selection mapped from
    /// the snapshot can be re-anchored if output scrolled before it was
    /// applied (D06).
    let scrollbackTotal: Int

    /// Per visible row, character boundaries as (UTF-16 offset, column).
    ///
    /// The point of the type: UTF-16 units and columns agree only for ASCII.
    /// CJK is two columns and one unit, astral emoji two and two, combining
    /// marks zero columns and one or more units.
    private let rowBoundaries: [[(offset: Int, column: Int)]]
    /// Each row's UTF-16 length, for clamping past the trimmed tail.
    private let rowLengths: [Int]

    /// - Parameter grid: the snapshot whose visible rows become the text.
    /// - Parameter selection: the current selection, if any.
    /// - Parameter scrollOffset: rows scrolled back; rows are read as document
    ///   rows, so the document-anchored `selection` indexes directly.
    init(grid: Grid, selection: SelectionRange?, scrollOffset: Int = 0) {
        var text = ""
        var lineStarts: [Int] = []
        lineStarts.reserveCapacity(grid.rows)
        var rowBoundaries: [[(offset: Int, column: Int)]] = []
        rowBoundaries.reserveCapacity(grid.rows)
        var rowLengths: [Int] = []
        rowLengths.reserveCapacity(grid.rows)

        for row in 0..<grid.rows {
            lineStarts.append(text.utf16.count)
            let (rowText, columns) = grid.rowTextWithColumns(row - scrollOffset)
            var boundaries: [(offset: Int, column: Int)] = []
            boundaries.reserveCapacity(columns.count)
            var utf16Offset = 0
            for (index, character) in rowText.enumerated() {
                if index < columns.count { boundaries.append((utf16Offset, columns[index])) }
                utf16Offset += character.utf16.count
            }
            rowBoundaries.append(boundaries)
            rowLengths.append(utf16Offset)
            text += rowText
            if row != grid.rows - 1 { text += "\n" }
        }

        self.text = text
        self.lineStarts = lineStarts
        self.rows = grid.rows
        self.columns = grid.columns
        self.cursorRow = grid.cursor.row
        self.cursorColumn = grid.cursor.column
        self.scrollOffset = scrollOffset
        self.scrollbackTotal = grid.scrollback.totalPushed
        self.rowBoundaries = rowBoundaries
        self.rowLengths = rowLengths

        // Stored properties aren't all set yet, so this asks a local index.
        let index = RowIndex(
            lineStarts: lineStarts, rowBoundaries: rowBoundaries, rowLengths: rowLengths,
            textLength: text.utf16.count, scrollOffset: scrollOffset)
        self.cursorOffset = index.offset(documentRow: grid.cursor.row, column: grid.cursor.column)
        if let selection, selection.isRectangular {
            let ranges = index.rectangle(selection)
            self.selectedRanges = ranges
            self.selectedRange = ranges.first ?? NSRange(location: cursorOffset, length: 0)
        } else if let selection {
            let range = index.range(for: selection)
            self.selectedRange = range
            self.selectedRanges = range.length == 0 ? [] : [range]
        } else {
            self.selectedRange = NSRange(location: cursorOffset, length: 0)
            self.selectedRanges = []
        }
    }

    /// The row tables, for turning a document cell into a UTF-16 offset.
    private struct RowIndex {
        let lineStarts: [Int]
        let rowBoundaries: [[(offset: Int, column: Int)]]
        let rowLengths: [Int]
        let textLength: Int
        let scrollOffset: Int

        func range(for selection: SelectionRange) -> NSRange {
            // Both ends of a selection are cells it includes; an NSRange
            // ends after its last unit. The end is therefore the boundary
            // after the character in the last selected cell — a whole
            // grapheme, however many UTF-16 units or columns it takes.
            let lower = min(selection.start, selection.end)
            let upper = max(selection.start, selection.end)
            let start = offset(documentRow: lower.row, column: lower.column)
            let end = offset(after: upper.column, documentRow: upper.row)
            return NSRange(location: min(start, end), length: abs(end - start))
        }

        func rectangle(_ selection: SelectionRange) -> [NSRange] {
            let first = max(-scrollOffset, selection.start.row)
            let last = min(lineStarts.count - 1 - scrollOffset, selection.end.row)
            guard first <= last else { return [] }
            return (first...last).compactMap { row in
                let start = offset(after: selection.start.column - 1, documentRow: row)
                let end = offset(after: selection.end.column, documentRow: row)
                guard end > start else { return nil }
                return NSRange(location: start, length: end - start)
            }
        }

        /// Clamps to the viewport's ends and the row's trimmed tail, so an
        /// off-screen selection reports its visible part.
        func offset(documentRow: Int, column: Int) -> Int {
            let row = documentRow + scrollOffset
            guard row >= 0 else { return 0 }
            guard row < lineStarts.count else { return textLength }
            let start = lineStarts[row]
            if let exact = rowBoundaries[row].last(where: { $0.column <= column }) {
                return start + (exact.column == column ? exact.offset : rowLengths[row])
            }
            return start + min(rowLengths[row], max(0, column))
        }

        /// The offset just past the character in `column`: the next
        /// character's start, or the row's end when it is the last. A column
        /// past the trimmed tail ends at the row's end; rows off the viewport
        /// clamp to its ends.
        func offset(after column: Int, documentRow: Int) -> Int {
            let row = documentRow + scrollOffset
            guard row >= 0 else { return 0 }
            guard row < lineStarts.count else { return textLength }
            let start = lineStarts[row]
            let boundaries = rowBoundaries[row]
            guard let index = boundaries.lastIndex(where: { $0.column <= column }) else {
                return start + min(rowLengths[row], max(0, column + 1))
            }
            let next = index + 1 < boundaries.count ? boundaries[index + 1].offset : rowLengths[row]
            return start + next
        }
    }

    // MARK: - The two conversions

    func offset(documentRow: Int, column: Int) -> Int {
        RowIndex(
            lineStarts: lineStarts, rowBoundaries: rowBoundaries, rowLengths: rowLengths,
            textLength: text.utf16.count, scrollOffset: scrollOffset
        ).offset(documentRow: documentRow, column: column)
    }

    /// A cell and how many columns its character occupies.
    struct CellSpan: Equatable {
        var row: Int
        var column: Int
        var columns: Int
    }

    /// The cell an offset falls in and its width in columns: one for ASCII
    /// and combining sequences, two for wide characters. Drawing a range
    /// needs the width, or it clips half a CJK character.
    func cellSpan(forOffset offset: Int) -> CellSpan {
        let cell = cell(forOffset: offset)
        guard row(cell.row) else { return CellSpan(row: cell.row, column: cell.column, columns: 1) }
        let boundaries = rowBoundaries[cell.row]
        guard let index = boundaries.lastIndex(where: { $0.column <= cell.column })
        else { return CellSpan(row: cell.row, column: cell.column, columns: 1) }
        let next = index + 1 < boundaries.count ? boundaries[index + 1].column : nil
        // Width is the gap to the next character; one at the row's end.
        let width = next.map { max(1, $0 - boundaries[index].column) } ?? 1
        return CellSpan(row: cell.row, column: cell.column, columns: width)
    }

    private func row(_ index: Int) -> Bool { index >= 0 && index < rowBoundaries.count }

    /// The visible row and column an offset falls in, never splitting a
    /// character; past a trimmed tail, the column the tail would reach.
    func cell(forOffset offset: Int) -> (row: Int, column: Int) {
        guard !lineStarts.isEmpty else { return (0, 0) }
        let clamped = min(max(0, offset), text.utf16.count)
        var row = 0
        for (index, start) in lineStarts.enumerated() where start <= clamped { row = index }
        let within = clamped - lineStarts[row]
        guard let boundary = rowBoundaries[row].last(where: { $0.offset <= within }) else {
            return (row, within)
        }
        // Past the tail: keep counting columns, so blanks still map.
        if within > rowLengths[row] - 1, within >= rowLengths[row] {
            return (row, boundary.column + (within - boundary.offset))
        }
        return (row, boundary.column)
    }

    // MARK: - A selection an assistive client sets

    /// The document cell a UTF-16 offset names: the character containing it, so
    /// a range edge never splits a wide character or a combining sequence. The
    /// column stays inside the viewport's last column when the offset falls on
    /// the line separator after a full row. `nil` when the offset is outside
    /// the snapshot's text.
    func documentPoint(forOffset offset: Int) -> SelectionPoint? {
        guard offset >= 0, offset <= text.utf16.count, columns > 0 else { return nil }
        let cell = cell(forOffset: offset)
        return SelectionPoint(row: cell.row - scrollOffset, column: min(cell.column, columns - 1))
    }

    /// The document range an assistive client's UTF-16 range names — the
    /// inverse of `selectedRange`. `nil` when the range is empty, negative or
    /// not wholly inside the text this snapshot covers: a range computed before
    /// the grid changed is then ignored instead of selecting other text.
    ///
    /// A range edge on a row's line separator snaps to that row's last cell: a
    /// selection covers cells, not the separators between rows, so copy joins
    /// rows by its own rule (D03).
    func documentRange(for range: NSRange) -> SelectionRange? {
        let length = text.utf16.count
        guard range.location >= 0, range.length > 0,
            range.location <= length, range.length <= length - range.location,
            let start = documentPoint(forOffset: range.location),
            var end = documentPoint(forOffset: range.location + range.length - 1)
        else { return nil }
        // The range is inclusive of cells: a wide character's end is its
        // second column, or the highlight clips half of it.
        let span = cellSpan(forOffset: range.location + range.length - 1)
        end.column = min(end.column + max(1, span.columns) - 1, columns - 1)
        return SelectionRange(start: start, end: end)
    }
}
