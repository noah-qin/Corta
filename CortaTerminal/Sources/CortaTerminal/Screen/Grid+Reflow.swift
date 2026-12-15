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

/// Reflow: re-wrapping the document when the column count changes.
///
/// The `wrapped` flag is the source of truth (`DECISIONS.md` D03): consecutive
/// rows joined by it are one logical line, and reflow re-wraps logical
/// lines at the new width. A logical line can span the scrollback/screen
/// boundary — a long wrapped command whose early rows already scrolled into
/// history while its tail is still on screen — so this operates on
/// scrollback and screen as one flattened document, not two independent
/// pieces, and only splits them back apart once every row has its new
/// width.
///
/// Not applied to the alternate screen: it has no scrollback, and a
/// full-screen application redraws itself on `SIGWINCH`, so re-wrapping
/// what it drew would corrupt its own model of the screen (`Grid.resize`
/// guards this — see its call site).
/// Where a reflow moved each row, for whatever holds absolute rows
/// (`totalPushed + screenRow`) outside the grid — command records, the
/// shell-integration state. A row maps to the row its first cell went to.
struct RowRemap: Sendable, Equatable {
    /// Absolute row of the old document's first row (scrollback index 0).
    let oldBase: Int
    let newBase: Int
    /// Where each old row's first cell went, in new document rows and columns.
    let newRowOfOldRow: [Int]
    let newColumnOfOldRow: [Int]
    let newRowCount: Int
    let newColumns: Int

    func map(_ absolute: Int) -> Int {
        let row = absolute - oldBase
        if row < 0 { return absolute + (newBase - oldBase) }
        if row >= newRowOfOldRow.count {
            return newBase + newRowCount + (row - newRowOfOldRow.count)
        }
        return newBase + newRowOfOldRow[row]
    }

    /// A prompt's end column after the reflow: kept only while it still lies
    /// on the prompt's own (mapped) row, which is what a prompt-end column
    /// means (`CommandRecord.promptEndColumn`).
    func promptEndColumn(promptRow: Int, column: Int) -> Int? {
        guard let position = mapPosition(row: promptRow, column: column),
            position.row == map(promptRow)
        else { return nil }
        return position.column
    }

    /// Where the cell at `column` of an old row went, when that is certain:
    /// the cells from the row's start to it still fit on one new row, so
    /// nothing between them wrapped. `nil` otherwise — a wide pair pushed
    /// to the next row would shift the count, and a guess is worse than
    /// none for what reads it (where a typed command starts).
    func mapPosition(row absolute: Int, column: Int) -> (row: Int, column: Int)? {
        let row = absolute - oldBase
        guard row >= 0, row < newRowOfOldRow.count else { return (map(absolute), column) }
        let newColumn = newColumnOfOldRow[row] + column
        guard newColumn < newColumns else { return nil }
        return (newBase + newRowOfOldRow[row], newColumn)
    }
}

extension Grid {
    /// Re-wraps the whole document at `newColumns`, producing exactly
    /// `newRows` screen rows (padding with blanks if the reflowed document
    /// is shorter) and moving everything above that back into scrollback.
    /// The cursor keeps its logical position — the same character, not the
    /// same (row, column) — by tracking a cell index within its logical line
    /// through the rewrap rather than trying to translate coordinates
    /// directly. Past the line's last character it keeps its distance from
    /// it, and a pending wrap stays pending.
    mutating func reflow(toColumns newColumns: Int, newRows: Int) {
        guard newColumns > 0 else { return }
        let oldScrollbackCount = scrollback.count
        let oldRowCount = oldScrollbackCount + lines.count
        guard oldRowCount > 0 else {
            columns = newColumns
            lines = ScreenLines(repeating: Line(), count: newRows)
            return
        }

        let cursorOldRow = min(oldScrollbackCount + cursor.row, oldRowCount - 1)
        // A pending wrap sits after the last column's character, not on it.
        var historyReader = Scrollback.LineReader()
        let retention = Retention(history: scrollback.limit, screen: newRows,
            prune: newColumns < columns && oldScrollbackCount > Scrollback.defaultLimit)
        let rewrapped = Self.rewrap(
            rowCount: oldRowCount, retention: retention, appendLineAt: { index, cells in
                if index < oldScrollbackCount {
                    return scrollback.appendCells(at: index, reader: &historyReader, into: &cells)
                }
                let line = lines[index - oldScrollbackCount]
                cells.append(contentsOf: line.cells)
                return (line.wrapped, line.mark)
            }, toColumns: newColumns,
            cursor: (cursorOldRow, cursor.column + (pendingWrap ? 1 : 0)))
        let oldBase = scrollback.totalPushed - oldScrollbackCount

        let totalRows = rewrapped.rows.count
        let historyCount =
            newRows < rows && scrollback.limit > 0
            ? Self.historyCountForShrink(
                totalRows: totalRows, cursorRow: rewrapped.cursorRow, newRows: newRows,
                lineAt: { rewrapped.rows[$0] })
            : Self.rowsToHistory(of: totalRows, keepingOnScreen: rewrapped.cursorRow, rows: newRows)
        // Counting on, never back: anchors (a scroll position, a search
        // match, a selection) re-anchor by how far `totalPushed` grew. A
        // narrower reflow pushes more rows than there were; a wider one
        // fewer, and then the history's rows renumber as though the
        // difference had been evicted.
        let newBase = max(scrollback.totalPushed - historyCount, oldBase)
        let newScrollback = retention.rebuild(rewrapped.rows, count: historyCount, base: newBase)
        rowRemaps.append(
            RowRemap(
                oldBase: oldBase, newBase: newBase,
                newRowOfOldRow: rewrapped.starts.map(\.row),
                newColumnOfOldRow: rewrapped.starts.map(\.column),
                newRowCount: totalRows, newColumns: newColumns))
        var newScreen = ContiguousArray(
            rewrapped.rows[historyCount..<min(historyCount + newRows, totalRows)])
        if newScreen.count < newRows {
            newScreen.append(contentsOf: repeatElement(Line(), count: newRows - newScreen.count))
        }

        scrollback = newScrollback
        lines = ScreenLines(newScreen)
        columns = newColumns

        let cursorScreenRow = rewrapped.cursorRow - historyCount
        cursor.row = min(max(0, cursorScreenRow), newRows - 1)
        cursor.column = min(max(0, rewrapped.cursorColumn), newColumns - 1)
        pendingWrap = cursorScreenRow >= 0 && rewrapped.cursorPendingWrap && autowrapEnabled
    }

    /// A width change without a height shrink, or a grid without history:
    /// keep the cursor on screen and discard the surplus at the bottom.
    private static func rowsToHistory(of totalRows: Int, keepingOnScreen cursorRow: Int, rows: Int) -> Int {
        guard totalRows > rows else { return 0 }
        return min(totalRows - rows, max(0, cursorRow - (rows - 1)))
    }

    private struct Retention {
        let history: Int
        let screen: Int
        // With default-sized histories, changing the allocation pattern
        // can leave more pages resident even after cold compression.
        let prune: Bool
        var released = 0

        // Before the cursor chain, the cursor must land at or beyond
        // rows.count. Both screen splits can keep at most one screen
        // before it. Leave slots in place for the remap and release
        // cells in batches so later wraps can reuse them.
        mutating func releasePrefix(of rows: inout [Line]) {
            guard rows.count > history else { return }
            let end = rows.count - history - screen
            guard end - released >= 256 else { return }
            for row in released..<end { rows[row] = Line() }
            released = end
        }

        func rebuild(_ rows: [Line], count historyCount: Int, base: Int) -> Scrollback {
            // The ring would immediately evict this prefix. Keep its absolute
            // numbering for anchors and the remap without copying its cells.
            let skipped = prune ? max(0, historyCount - history) : 0
            var newScrollback = Scrollback(limit: history, alreadyPushed: base + skipped)
            for index in skipped..<historyCount { newScrollback.push(rows[index]) }
            return newScrollback
        }
    }

    /// Rewraps `rows` — already known to obey the `wrapped`-chain
    /// convention — into rows of `newColumns` width, preserving cell
    /// content and attributes, one logical line (one wrap chain) at a time.
    /// Reports where the cell at (`cursorRow`, `cursorColumn`) of `rows`
    /// lands afterwards, in the same (row, column) numbering as the
    /// returned `rows`. The column may lie past the row's stored cells:
    /// a row keeps only up to its last written cell, and blanks are trimmed.
    ///
    /// Each old row's mark (OSC 133) moves to the new row holding that old
    /// row's first cell; where two land on one row, a prompt mark wins over
    /// an output-start one. `newStartOfOldRow` is where each old row's first
    /// cell went.
    private static func rewrap(
        rowCount: Int, retention: Retention,
        appendLineAt: (Int, inout [Cell]) -> (wrapped: Bool, mark: LineMark), toColumns newColumns: Int,
        cursor: (row: Int, column: Int)
    ) -> Wrapped {
        var result: [Line] = []
        result.reserveCapacity(rowCount)
        var window = retention
        var newStartOfOldRow: [(row: Int, column: Int)] = []
        newStartOfOldRow.reserveCapacity(rowCount)
        var cursorRow = 0
        var cursorColumn = 0
        var cursorPendingWrap = false

        var index = 0
        // Reuse scratch storage across logical lines instead of allocating
        // two arrays for each of hundreds of thousands of history lines.
        var cells: [Cell] = []
        var rowStarts: [Int] = []
        var rowMarks: [LineMark] = []
        while index < rowCount {
            let chainStart = index
            cells.removeAll(keepingCapacity: true)
            rowStarts.removeAll(keepingCapacity: true)
            rowMarks.removeAll(keepingCapacity: true)
            while true {
                rowStarts.append(cells.count)
                let metadata = appendLineAt(index, &cells)
                rowMarks.append(metadata.mark)
                let isLast = !metadata.wrapped || index == rowCount - 1
                index += 1
                if isLast { break }
            }
            while let last = cells.last, last.isBlank { cells.removeLast() }

            // The chain holding the cursor's row claims it, by row rather
            // than by cell count: the cursor may sit on blanks a row never
            // stored, past every cell the chain has.
            let target: Int? =
                (chainStart..<index).contains(cursor.row)
                ? rowStarts[cursor.row - chainStart] + cursor.column : nil

            var wrapped = wrapCells(cells, toColumns: newColumns, cursorAt: target, rowStarts: rowStarts)
            if target != nil {
                cursorRow = result.count + wrapped.cursorRow
                cursorColumn = wrapped.cursorColumn
                cursorPendingWrap = wrapped.cursorPendingWrap
            }
            for (offset, start) in wrapped.starts.enumerated() {
                newStartOfOldRow.append((result.count + start.row, start.column))
                let mark = rowMarks[offset]
                guard mark != .none else { continue }
                let existing = wrapped.rows[start.row].mark
                if existing == .none || (mark.isPrompt && !existing.isPrompt) {
                    wrapped.rows[start.row].mark = mark
                }
            }
            result.append(contentsOf: wrapped.rows)

            if window.prune, index <= cursor.row { window.releasePrefix(of: &result) }
        }
        return Wrapped(
            rows: result, cursorRow: cursorRow, cursorColumn: cursorColumn,
            cursorPendingWrap: cursorPendingWrap, starts: newStartOfOldRow)
    }

    /// Rows wrapped to a width: the new rows, where the cursor lands in
    /// them, and where each old row's first cell went.
    private struct Wrapped {
        var rows: [Line]
        var cursorRow: Int
        var cursorColumn: Int
        var cursorPendingWrap: Bool
        var starts: [(row: Int, column: Int)]
    }

    /// Packs one logical line's cells into rows of `newColumns` width,
    /// never splitting a wide pair across rows — the same rule `writeWide`
    /// applies when it first produces a pair, replicated here so a re-wrap
    /// doesn't tear one apart.
    /// `rowStarts` are cell indices, ascending; `rowOfStart` gives the row and
    /// column each lands at — one past the last cell (trimmed blanks) is
    /// where the last row ends.
    ///
    /// A `targetIndex` past the last cell is that many blanks after it, laid
    /// out as though they were cells and kept on the last row, clamped to
    /// its margin. Exactly at the margin it is a pending wrap: the next
    /// character continues the line on a new row, as it would have before.
    private static func wrapCells(
        _ cells: [Cell], toColumns newColumns: Int, cursorAt targetIndex: Int?, rowStarts: [Int]
    ) -> Wrapped {
        if cells.isEmpty {
            // Rows of blanks trimmed to nothing: every start is this one row.
            let blanks = targetIndex ?? 0
            return Wrapped(
                rows: [Line()], cursorRow: 0, cursorColumn: min(blanks, newColumns - 1),
                cursorPendingWrap: blanks >= newColumns,
                starts: Array(repeating: (0, 0), count: rowStarts.count))
        }
        var packer = RowPacker(
            columns: newColumns, cellCount: cells.count, targetIndex: targetIndex, rowStarts: rowStarts)
        var i = 0
        while i < cells.count {
            // Most logical lines contain no wide pairs. Copy their cells in
            // row-sized runs, preserving every colour/attribute, instead of
            // growing and assigning the row once for each cell.
            if cells[i].attributes.rawValue & CellAttributes.widePair.rawValue == 0 {
                i = packer.appendNarrowRun(of: cells, from: i)
            } else {
                i = packer.appendPair(of: cells, at: i)
            }
        }
        return packer.finish()
    }

    /// The rows one logical line is being packed into, and where its row
    /// starts and the cursor land.
    private struct RowPacker {
        let columns: Int
        let cellCount: Int
        let targetIndex: Int?
        let rowStarts: [Int]
        var rows: [Line] = []
        var current = Line()
        var column = 0
        var cursorRow = 0
        var cursorColumn = 0
        var rowOfStart: [(row: Int, column: Int)] = []

        init(columns: Int, cellCount: Int, targetIndex: Int?, rowStarts: [Int]) {
            self.columns = columns
            self.cellCount = cellCount
            self.targetIndex = targetIndex
            self.rowStarts = rowStarts
            current.reserveCapacity(min(columns, cellCount))
            rowOfStart.reserveCapacity(rowStarts.count)
        }

        /// Ends the current row as wrapped and starts the next, sized for
        /// what is left from `index`.
        mutating func wrap(before index: Int) {
            current.wrapped = true
            rows.append(current)
            current = Line()
            current.reserveCapacity(min(columns, cellCount - index))
            column = 0
        }

        /// Notes where cell `index` lands, for the row starts at or before
        /// it and for the cursor.
        mutating func record(_ index: Int) {
            while rowOfStart.count < rowStarts.count, rowStarts[rowOfStart.count] <= index {
                rowOfStart.append((rows.count, column))
            }
            guard let targetIndex, index == targetIndex else { return }
            cursorRow = rows.count
            cursorColumn = column
        }

        /// Copies the narrow cells from `start` up to the row's end or the
        /// next wide pair in one run. Returns the next index.
        mutating func appendNarrowRun(of cells: [Cell], from start: Int) -> Int {
            if column >= columns { wrap(before: start) }
            var end = start + 1
            let limit = min(cells.count, start + columns - column)
            while end < limit, cells[end].attributes.rawValue & CellAttributes.widePair.rawValue == 0 { end += 1 }
            while rowOfStart.count < rowStarts.count, rowStarts[rowOfStart.count] < end {
                rowOfStart.append((rows.count, column + max(0, rowStarts[rowOfStart.count] - start)))
            }
            if let targetIndex, targetIndex >= start, targetIndex < end {
                cursorRow = rows.count
                cursorColumn = column + targetIndex - start
            }
            current.appendNarrowCells(cells[start..<end])
            column += end - start
            return end
        }

        /// Places the wide pair (or lone wide half) at `index`, never split
        /// across rows. Returns the next index.
        mutating func appendPair(of cells: [Cell], at index: Int) -> Int {
            let cell = cells[index]
            // A lead whose spacer is missing is drawn narrow rather than read
            // past: the grid never writes one, but a reflow must not trust
            // that, since an out-of-range read here takes the app down.
            let hasSpacer = index + 1 < cells.count && cells[index + 1].attributes.contains(.wideSpacer)
            let width = cell.attributes.contains(.wide) && hasSpacer ? 2 : 1
            if width > columns || (width == 1 && cell.attributes.contains(.wide)) {
                // Degenerate: a pair that could never fit even alone (a
                // 1-column grid), or an orphaned lead. Demote to narrow
                // rather than loop forever.
                var demoted = cell
                demoted.attributes.remove(.wide)
                if column >= columns { wrap(before: index) }
                record(index)
                current[column] = demoted
                column += 1
                return index + (hasSpacer ? 2 : 1)
            }
            if column + width > columns { wrap(before: index) }
            record(index)
            current[column] = cell
            if width == 2 {
                current[column + 1] = cells[index + 1]
            }
            column += width
            return index + width
        }

        /// The last row, the starts past the last cell, and a cursor past
        /// it as that many blanks on the last row, clamped to its margin;
        /// exactly at the margin it is a pending wrap.
        mutating func finish() -> Wrapped {
            rows.append(current)
            while rowOfStart.count < rowStarts.count { rowOfStart.append((rows.count - 1, column)) }
            var cursorPendingWrap = false
            if let targetIndex, targetIndex >= cellCount {
                let target = column + (targetIndex - cellCount)
                cursorRow = rows.count - 1
                cursorColumn = min(target, columns - 1)
                cursorPendingWrap = target >= columns
            }
            return Wrapped(
                rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn,
                cursorPendingWrap: cursorPendingWrap, starts: rowOfStart)
        }
    }
}
