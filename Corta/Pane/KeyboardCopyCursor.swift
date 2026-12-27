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

import CortaTerminal

/// A keyboard selection is anchored to the same document as a mouse drag.
/// No keystroke in this model generates terminal input.
nonisolated struct KeyboardCopyCursor {
    enum Shape { case character, line, rectangle }
    enum Move {
        case left, right, up, down, lineStart, lineEnd, first, last
        case pageUp, pageDown, previousWord, nextWord
    }
    enum Command { case previous, next, current }

    private(set) var head: SelectionPoint
    private var anchor: SelectionPoint?
    private var shape = Shape.character
    private var picked: SelectionRange?
    private var totalPushed: Int
    private let generation: UInt64
    private let entryOffset: Int
    private let entryTotal: Int

    init(grid: Grid, scrollOffset: Int) {
        entryOffset = scrollOffset
        entryTotal = grid.scrollback.totalPushed
        totalPushed = entryTotal
        generation = grid.linesGeneration
        head = SelectionPoint(row: grid.cursor.row - scrollOffset, column: grid.cursor.column)
        normalize(in: grid)
    }

    func restoredOffset(in grid: Grid) -> Int {
        guard entryOffset > 0, grid.linesGeneration == generation else { return 0 }
        let growth = max(0, grid.scrollback.totalPushed - entryTotal)
        return min(grid.scrollback.count, entryOffset + growth)
    }

    func visibleOffset(from offset: Int, in grid: Grid) -> Int {
        let top = max(-grid.scrollback.count, min(head.row, max(-offset, head.row - grid.rows + 1)))
        return max(0, -top)
    }

    /// Reject evicted rows and a new screen. The pane additionally checks
    /// the exact text for rewrites before copying or extending a selection.
    mutating func reanchor(in grid: Grid) -> Bool {
        guard generation == grid.linesGeneration else { return false }
        let growth = max(0, grid.scrollback.totalPushed - totalPushed)
        totalPushed = grid.scrollback.totalPushed
        head.row -= growth
        anchor?.row -= growth
        if growth > 0 { picked = picked?.shifted(byScrollbackGrowth: growth) }
        let rows = grid.documentRowRange
        return rows.contains(head.row) && rows.contains(anchor?.row ?? head.row)
            && rows.contains(picked?.start.row ?? head.row) && rows.contains(picked?.end.row ?? head.row)
    }

    func selection(in grid: Grid) -> SelectionRange {
        if let picked { return picked }
        let start = anchor ?? head
        switch shape {
        case .character:
            var range = SelectionRange(anchor: start, head: head)
            if grid.documentLine(range.end.row)[range.end.column].attributes.contains(.wide) {
                range.end.column = min(grid.columns - 1, range.end.column + 1)
            }
            return range
        case .line:
            return Selection.range(from: start, to: head, unit: .logicalLine, in: grid)
        case .rectangle:
            return SelectionRange(rectangleFrom: start, to: head)
        }
    }

    mutating func toggle(_ next: Shape) {
        picked = nil
        if anchor != nil && shape == next {
            reset()
        } else {
            anchor = anchor ?? head
            shape = next
        }
    }

    mutating func move(_ direction: Move, in grid: Grid) {
        picked = nil
        switch direction {
        case .left: head.column -= 1
        case .right:
            head.column += grid.documentLine(head.row)[head.column].attributes.contains(.wide) ? 2 : 1
        case .up: head.row -= 1
        case .down: head.row += 1
        case .pageUp: head.row -= max(1, grid.rows - 1)
        case .pageDown: head.row += max(1, grid.rows - 1)
        case .first: head = SelectionPoint(row: -grid.scrollback.count, column: 0)
        case .last: head = SelectionPoint(row: grid.rows - 1, column: 0)
        case .lineStart: head.column = 0
        case .lineEnd: head.column = grid.documentLine(head.row).count - 1
        case .previousWord, .nextWord: moveWord(backward: direction == .previousWord, in: grid)
        }
        normalize(in: grid)
    }

    private mutating func normalize(in grid: Grid) {
        head.row = min(grid.rows - 1, max(-grid.scrollback.count, head.row))
        head.column = min(grid.columns - 1, max(0, head.column))
        if head.column > 0 && grid.documentLine(head.row)[head.column].attributes.contains(.wideSpacer) {
            head.column -= 1
        }
    }

    /// Move between whitespace-delimited shell tokens. Bound the work to two
    /// physical rows per key even across an exceptionally long wrap chain.
    private mutating func moveWord(backward: Bool, in grid: Grid) {
        var line = grid.documentLine(head.row)
        var column = head.column
        func space(_ index: Int) -> Bool {
            line[index].scalar == 0x20 && !line[index].attributes.contains(.wideSpacer)
        }
        if backward {
            if column == 0 && head.row > -grid.scrollback.count {
                head.row -= 1
                line = grid.documentLine(head.row)
                column = line.count
            }
            while column > 0 && space(column - 1) { column -= 1 }
            while column > 0 && !space(column - 1) { column -= 1 }
        } else {
            while column < line.count && !space(column) { column += 1 }
            while column < line.count && space(column) { column += 1 }
            if column >= line.count && head.row < grid.rows - 1 {
                head.row += 1
                line = grid.documentLine(head.row)
                column = 0
                while column < line.count && space(column) { column += 1 }
            }
        }
        head.column = column
    }

    mutating func pickToken(in grid: Grid) {
        reset()
        let scan = LinkDetection.ScanLine(containing: head.row, in: grid)
        guard let text = scan.text else { return }
        let point = head
        func contains(_ range: SelectionRange) -> Bool { range.start <= point && point <= range.end }
        if let link = LinkDetection.links(in: text).first(where: { contains($0.range) }) {
            picked = link.range
        } else if let file = FileReferenceDetection.references(in: text).first(where: { contains($0.range) }) {
            picked = file.range
        } else {
            picked = Selection.range(at: point, unit: .word, in: grid)
        }
    }

    mutating func pickCommand(_ direction: Command, in grid: Grid, records: ArraySlice<CommandRecord>) {
        guard !grid.isAlternateScreenActive else { return }
        let current = head.row + totalPushed
        let index: Int?
        switch direction {
        case .previous:
            index = records.lastIndex { $0.endRow != nil && ($0.outputStartRow.map { $0 < current } == true) }
        case .next:
            index = records.firstIndex { $0.endRow != nil && $0.outputStartRow != nil && $0.promptRow > current }
        case .current:
            index = records.lastIndex { $0.endRow != nil && $0.promptRow <= current }
        }
        guard let index else { return }
        let next = records[records.index(after: index)...].first?.promptRow
        guard let range = PaneOutputLines.markedOutput(of: records[index], in: grid, before: next) else { return }
        reset()
        head = range.start
        picked = range
    }

    private mutating func reset() {
        anchor = nil
        picked = nil
        shape = .character
    }
}
