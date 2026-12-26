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

/// What a row means to the shell (OSC 133). It rides on the `Line`, like
/// `wrapped`, because rows scroll and reflow and anything keyed by position
/// drifts; it fits existing padding, so it costs nothing.
public enum LineMark: UInt8, Sendable {
    case none = 0
    /// A prompt whose command has not finished.
    case prompt = 1
    case promptSucceeded = 2
    case promptFailed = 3
    /// Where output begins (`C`): otherwise "the last command's output" must be
    /// guessed as one row past the prompt, wrong for a two-line prompt.
    case outputStart = 4
    /// SIGINT-style exit status, retained even when command history is disabled.
    case promptInterrupted = 5

    /// Not `!= .none`: jumping to an output-start mark lands a line low.
    public var isPrompt: Bool {
        switch self {
        case .prompt, .promptSucceeded, .promptFailed, .promptInterrupted: return true
        case .none, .outputStart: return false
        }
    }

    /// A prompt whose command reported how it ended: the rows that carry a
    /// status rule.
    public var hasOutcome: Bool {
        switch self {
        case .promptSucceeded, .promptFailed, .promptInterrupted: return true
        case .none, .prompt, .outputStart: return false
        }
    }
}

/// One row of the grid. Variable length — cells only up to the last written
/// column; reading past the end yields `Cell.blank` (D05) — and carrying
/// `wrapped` (D03).
public struct Line: Equatable, Sendable {
    /// No trailing blanks after `trimTrailingBlanks()`; may have them while
    /// editing.
    public private(set) var cells: ContiguousArray<Cell>

    /// A wide glyph can leave a painted, unused column at the margin. Keep
    /// its background for display without copying it into the logical text.
    enum Ending: UInt8, Sendable { case hard, soft, paintedMargin }
    var ending: Ending = .hard
    var textCount: Int { cells.count - (ending == .paintedMargin ? 1 : 0) }

    /// Continued because text reached the margin, not because of a newline.
    public var wrapped: Bool {
        get { ending != .hard }
        set {
            if !newValue { ending = .hard } else if ending == .hard { ending = .soft }
        }
    }

    public var mark: LineMark = .none

    public init(wrapped: Bool = false) {
        self.cells = []
        self.wrapped = wrapped
    }

    /// A copy out of `Scrollback`'s shared arena — the read-side cost of the
    /// arena needing no growth headroom.
    init(wrapped: Bool, mark: LineMark = .none, cells: ArraySlice<Cell>, continuationBlanks: Int = 0) {
        self.cells = []
        self.wrapped = wrapped
        self.mark = mark
        if continuationBlanks == 0 {
            self.cells = ContiguousArray(cells)
        } else {
            self.cells.reserveCapacity(cells.count + continuationBlanks)
            self.cells.append(contentsOf: cells)
            grow(to: cells.count + continuationBlanks)
        }
    }

    /// The unused column before a wide pair wraps is not a typed space.
    /// Preserve any gap before the margin and any visible erase colour.
    mutating func endBeforeWideWrap(at column: Int, with template: Cell) {
        grow(to: column)
        erase(column..<(column + 1), with: template)
        if !template.isBlank { ending = .paintedMargin }
    }

    mutating func reserveCapacity(_ capacity: Int) { cells.reserveCapacity(capacity) }

    @inlinable public var count: Int { cells.count }

    @inlinable public var isEmpty: Bool { cells.isEmpty }

    /// Reads past the end are blank; writes past it pad with blanks.
    public subscript(column: Int) -> Cell {
        @inlinable get {
            guard column >= 0, column < cells.count else { return .blank }
            return cells[column]
        }
        @inline(__always)
        set {
            guard column >= 0 else { return }
            grow(to: column + 1)
            cells[column] = newValue
        }
    }

    /// Reflow already validated a contiguous narrow run and reserved its row.
    mutating func appendNarrowCells(_ contents: ArraySlice<Cell>) {
        cells.append(contentsOf: contents)
    }

    /// Install a wide pair with one growth and one mutable-buffer borrow,
    /// blanking any wide-pair half stranded at either edge.
    mutating func overwriteWide(_ lead: Cell, spacer: Cell, at column: Int, width: Int, pen: Pen) {
        if column < cells.count, cells[column].attributes.contains(.wideSpacer), column > 0 {
            cells[column - 1] = pen.eraseCell
        }
        if column + 1 < cells.count, cells[column + 1].attributes.contains(.wide), column + 2 < width {
            self[column + 2] = pen.eraseCell
        }
        grow(to: column + 2)
        cells.withUnsafeMutableBufferPointer { buffer in
            buffer[column] = lead
            buffer[column + 1] = spacer
        }
    }

    /// One in-row ASCII run: only the two ends can split a wide pair. Writes
    /// through the buffer pointer — `grow(to:)` already fixed the length, so
    /// per-element bounds checks are redundant.
    mutating func overwriteASCII(_ bytes: ArraySlice<UInt8>, at column: Int, pen: Pen) {
        guard !bytes.isEmpty, column >= 0 else { return }
        // Appending at the end cannot split a wide pair. Initialize
        // each new cell once instead of filling and replacing it.
        if column == cells.count && ending != .paintedMargin {
            cells.append(addingCapacity: bytes.count) { tail in
                for byte in bytes { tail.append(pen.cell(UInt32(byte))) }
            }
            return
        }
        let end = column + bytes.count
        if column < cells.count, cells[column].attributes.contains(.wideSpacer), column > 0 {
            cells[column - 1] = pen.eraseCell
        }
        if end - 1 < cells.count, cells[end - 1].attributes.contains(.wide), end < cells.count {
            cells[end] = pen.eraseCell
        }
        grow(to: end)
        let template = pen.cell(0x20)
        cells.withUnsafeMutableBufferPointer { buffer in
            var destination = column
            var cell = template
            for byte in bytes {
                cell.scalar = UInt32(byte)
                buffer[destination] = cell
                destination += 1
            }
        }
    }

    /// `count` copies of one narrow cell from `column` on: as `overwriteASCII`,
    /// only the two ends can part a wide pair.
    mutating func overwrite(repeating cell: Cell, count: Int, at column: Int, pen: Pen) {
        guard count > 0, column >= 0 else { return }
        let end = column + count
        if column < cells.count, cells[column].attributes.contains(.wideSpacer), column > 0 {
            cells[column - 1] = pen.eraseCell
        }
        if end - 1 < cells.count, cells[end - 1].attributes.contains(.wide), end < cells.count {
            cells[end] = pen.eraseCell
        }
        grow(to: end)
        cells.withUnsafeMutableBufferPointer { buffer in
            buffer[column..<end].update(repeating: cell)
        }
    }

    /// Whole-pair ideograph run: `bytes` holds three-byte sequences, each
    /// becoming a `.wide` lead and a `.wideSpacer`, from `column` on. As one
    /// `overwriteWide` per pair does, the two ends can part a wide pair —
    /// everything between is overwritten — and nothing shifts.
    mutating func overwriteIdeographs(_ bytes: ArraySlice<UInt8>, at column: Int, width: Int, pen: Pen) {
        let pairs = bytes.count / 3
        guard pairs > 0, column >= 0 else { return }
        let end = column + pairs * 2
        if column < cells.count, cells[column].attributes.contains(.wideSpacer), column > 0 {
            cells[column - 1] = pen.eraseCell
        }
        if end - 1 < cells.count, cells[end - 1].attributes.contains(.wide), end < width {
            self[end] = pen.eraseCell
        }
        grow(to: end)
        var lead = pen.cell(0x20)
        lead.attributes.insert(.wide)
        var spacer = pen.cell(0x20)
        spacer.attributes.insert(.wideSpacer)
        cells.withUnsafeMutableBufferPointer { buffer in
            bytes.withUnsafeBufferPointer { source in
                var destination = column
                var read = 0
                while read < source.count {
                    lead.scalar =
                        UInt32(source[read] & 0x0F) << 12 | UInt32(source[read + 1] & 0x3F) << 6
                        | UInt32(source[read + 2] & 0x3F)
                    buffer[destination] = lead
                    buffer[destination + 1] = spacer
                    destination += 2
                    read += 3
                }
            }
        }
    }

    public mutating func fill(_ cell: Cell, in range: Range<Int>) {
        let lower = max(0, range.lowerBound)
        guard range.upperBound > lower else { return }
        grow(to: range.upperBound)
        cells.withUnsafeMutableBufferPointer { buffer in
            buffer[lower..<range.upperBound].update(repeating: cell)
        }
    }

    /// A blank erase to the end drops the cells (a mostly empty screen stays
    /// cheap); one under a background colour is visible, so it is stored.
    public mutating func erase(_ range: Range<Int>, with template: Cell) {
        let lower = max(0, range.lowerBound)
        guard range.upperBound > lower else { return }
        if template.isBlank, range.upperBound >= cells.count {
            if lower < cells.count {
                if ending == .paintedMargin { ending = .soft }
                cells.removeSubrange(lower...)
            }
            return
        }
        fill(template, in: lower..<range.upperBound)
    }

    /// A narrower screen that does not reflow (the alternate screen): cells
    /// past the new width go, and so does a pair the margin now cuts, whose
    /// lead would otherwise stand alone in the last column.
    mutating func truncate(toWidth width: Int) {
        guard cells.count > width else { return }
        if ending == .paintedMargin { ending = .soft }
        cells.removeSubrange(max(0, width)...)
        if let last = cells.indices.last, cells[last].attributes.contains(.wide) {
            cells[last] = .blank
        }
        trimTrailingBlanks()
    }

    /// Keeps the allocation; a cleared row continues nothing.
    public mutating func clear() {
        cells.removeAll(keepingCapacity: true)
        wrapped = false
    }

    /// Empty a vacated screen slot without releasing its cell allocation.
    mutating func recycle() {
        clear()
        mark = .none
    }

    /// Number of cells remaining after trimming a row in place.
    var trimmedCount: Int {
        var end = cells.count
        while end > 0, cells[end - 1].isBlank { end -= 1 }
        return end
    }

    /// Remove padding at the end of a logical line. Soft wraps can end in
    /// spaces that belong to the text and must survive scrollback storage.
    public mutating func trimTrailingBlanks() {
        let end = trimmedCount
        if end < cells.count { cells.removeSubrange(end...) }
    }

    /// ICH; cells past `width` are lost, and editing breaks the wrap.
    public mutating func insertCells(_ count: Int, at column: Int, template: Cell, width: Int) {
        guard column >= 0, column < width else { return }
        let count = min(max(0, count), width - column)
        guard count > 0 else { return }
        grow(to: width)
        var col = width - 1
        while col >= column + count {
            cells[col] = cells[col - count]
            col -= 1
        }
        while col >= column {
            cells[col] = template
            col -= 1
        }
        wrapped = false
        if template.isBlank { trimTrailingBlanks() }
    }

    public mutating func deleteCells(_ count: Int, at column: Int, template: Cell, width: Int) {
        guard column >= 0, column < width else { return }
        let count = min(max(0, count), width - column)
        guard count > 0 else { return }
        grow(to: width)
        for col in column..<(width - count) {
            cells[col] = cells[col + count]
        }
        for col in (width - count)..<width {
            cells[col] = template
        }
        wrapped = false
        if template.isBlank { trimTrailingBlanks() }
    }

    @inline(__always)
    private mutating func grow(to length: Int) {
        // All overwrites grow to their exclusive end before writing.
        if ending == .paintedMargin && length >= cells.count { ending = .soft }
        let missing = length - cells.count
        guard missing > 0 else { return }
        cells.append(contentsOf: repeatElement(Cell.blank, count: missing))
    }
}
