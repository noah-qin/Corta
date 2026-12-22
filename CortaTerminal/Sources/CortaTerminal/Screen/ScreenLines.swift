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
import Synchronization

/// Positive delta scrolls up, negative down. Sequence numbers belong to a
/// ScreenLines generation; consumers detect a missing event and rebuild.
public struct ScrollEvent: Equatable, Sendable {
    public var top: Int16
    public var bottom: Int16
    public var delta: Int16
}

/// Process-wide: no two `ScreenLines` ever share a generation.
private let nextScreenLinesGeneration = Atomic<UInt64>(0)

/// Screen rows in a circular buffer: a full-screen scroll is one slot reset
/// and an index bump instead of `rows - 1` assignments.
struct ScreenLines: RandomAccessCollection, MutableCollection, Sendable {
    typealias Index = Int
    typealias Element = Line

    private var storage: ContiguousArray<Line>
    private var head = 0

    /// Revisions compare only within a generation: the alternate screen and a
    /// column change swap in a fresh instance whose stamps restart.
    let generation: UInt64

    /// Bumped by the only two ways a `Grid` touches a row (`_modify`, `rotateUp`).
    /// "Unchanged since", not "equal": a false "changed" costs a rebuild, never
    /// a stale row.
    private var revisions: ContiguousArray<UInt64>
    private var nextRevision: UInt64 = 0

    /// The renderer shifts its cache by the delta. Not `totalPushed`, which is
    /// silent on the alternate screen.
    static let scrollEventCapacity = 64
    private var scrollEvents = ContiguousArray<ScrollEvent>()
    private(set) var scrollEventsTotal: UInt64 = 0

    func scrollEvent(at sequence: UInt64) -> ScrollEvent? {
        guard sequence < scrollEventsTotal,
            scrollEventsTotal - sequence <= UInt64(scrollEvents.count) else { return nil }
        return scrollEvents[Int(sequence % UInt64(Self.scrollEventCapacity))]
    }

    private mutating func recordScroll(top: Int, bottom: Int, delta: Int) {
        let event = ScrollEvent(top: Int16(top), bottom: Int16(bottom), delta: Int16(delta))
        let index = Int(scrollEventsTotal % UInt64(Self.scrollEventCapacity))
        if scrollEvents.count < Self.scrollEventCapacity {
            scrollEvents.append(event)
        } else {
            scrollEvents[index] = event
        }
        scrollEventsTotal &+= 1
    }

    init(repeating line: Line, count: Int) {
        storage = ContiguousArray(repeating: line, count: count)
        revisions = ContiguousArray(repeating: 0, count: count)
        generation = nextScreenLinesGeneration.wrappingAdd(1, ordering: .relaxed).newValue
    }

    init(_ lines: ContiguousArray<Line>) {
        storage = lines
        revisions = ContiguousArray(repeating: 0, count: lines.count)
        generation = nextScreenLinesGeneration.wrappingAdd(1, ordering: .relaxed).newValue
    }

    var startIndex: Int { 0 }
    var endIndex: Int { storage.count }

    subscript(position: Int) -> Line {
        get { storage[physicalIndex(position)] }
        set {
            let index = physicalIndex(position)
            storage[index] = newValue
            stamp(index)
        }
        _modify {
            let index = physicalIndex(position)
            yield &storage[index]
            stamp(index)
        }
    }

    func withLine<R>(at position: Int, _ body: (borrowing Line) -> R) -> R {
        body(storage[physicalIndex(position)])
    }

    func revision(at position: Int) -> UInt64 {
        revisions[physicalIndex(position)]
    }

    /// What DECALN left: every row holds `cell` in its first `width` columns.
    /// True only while `nextRevision` has not moved, so any change to any row
    /// (or to the row count) since ends it. It rides on the value, so a copy
    /// changed on its own cannot vouch for another.
    private struct UniformFill: Sendable {
        var revision: UInt64
        var cell: Cell
        var width: Int
        var wrappedCleared: Bool
    }

    private var uniformFill: UniformFill?

    mutating func markUniform(_ cell: Cell, width: Int, wrappedCleared: Bool) {
        uniformFill = UniformFill(revision: nextRevision, cell: cell, width: width, wrappedCleared: wrappedCleared)
    }

    /// Whether every row still holds what `markUniform` recorded; with
    /// `wrappedCleared`, also that no row is marked wrapped.
    func isUniform(_ cell: Cell, width: Int, wrappedCleared: Bool) -> Bool {
        guard let fill = uniformFill, fill.revision == nextRevision else { return false }
        return fill.cell == cell && fill.width == width && (fill.wrappedCleared || !wrappedCleared)
    }

    @inline(__always)
    private mutating func stamp(_ physicalIndex: Int) {
        nextRevision &+= 1
        revisions[physicalIndex] = nextRevision
    }

    mutating func rotateUp(_ count: Int) {
        guard !storage.isEmpty else { return }
        let clamped = Swift.min(Swift.max(0, count), storage.count)
        for _ in 0..<clamped {
            storage[head].recycle()
            stamp(head)
            head += 1
            if head == storage.count { head = 0 }
        }
        if clamped > 0 { recordScroll(top: 0, bottom: storage.count - 1, delta: clamped) }
    }

    /// Rotate storage and revisions together; only exposed rows are stamped.
    ///
    /// A region that is small next to the screen is rotated in place, by three
    /// reversals: O(region height). A tall region with few rows outside it is
    /// cheaper the other way round: turn the whole ring, as a full-screen
    /// scroll does, then put back only the rows outside the region (the header
    /// above it and the footer below it), O(top + rows below + count). A
    /// status line under a full-height region, the usual shape of a shell
    /// prompt or a TUI, then costs the same at 25 rows and at 200.
    mutating func rotate(top: Int, bottom: Int, by delta: Int) {
        let height = bottom - top + 1
        let count = Swift.min(abs(delta), height)
        guard count > 0 else { return }
        let rows = storage.count
        let below = rows - 1 - bottom
        let head = head
        let exposed = delta > 0 ? (bottom - count + 1)...bottom : top...(top + count - 1)
        let shouldRotateWhole = count < height && top + below + 2 * count < height
        storage.withUnsafeMutableBufferPointer { lines in
            revisions.withUnsafeMutableBufferPointer { revisions in
                if shouldRotateWhole {
                    // `count < height <= rows`, so one wrap in either direction is enough.
                    if delta > 0 {
                        // The rows to drop lead the header; the turn then puts the
                        // header at the top, and the tail holds the footer followed by
                        // the dropped rows, which swap places.
                        Self.rotateLeft(lines, revisions, head: head, 0, top + count - 1, by: top)
                        let turned = head + count >= rows ? head + count - rows : head + count
                        Self.rotateLeft(lines, revisions, head: turned, bottom - count + 1, rows - 1, by: below)
                        self.head = turned
                    } else {
                        // The mirror: the footer moves in front of the rows to drop,
                        // the turn goes backwards, and the header swaps with them.
                        Self.rotateLeft(lines, revisions, head: head, bottom - count + 1, rows - 1, by: count)
                        let turned = head - count < 0 ? head - count + rows : head - count
                        Self.rotateLeft(lines, revisions, head: turned, 0, top + count - 1, by: count)
                        self.head = turned
                    }
                } else {
                    Self.rotateLeft(lines, revisions, head: head, top, bottom, by: delta > 0 ? count : height - count)
                }
                let finalHead = self.head
                for row in exposed {
                    let index = finalHead + row
                    let physical = index < rows ? index : index - rows
                    lines[physical].recycle()
                    nextRevision &+= 1
                    revisions[physical] = nextRevision
                }
            }
        }
        recordScroll(top: top, bottom: bottom, delta: delta > 0 ? count : -count)
    }

    mutating func append<S: Sequence>(contentsOf newElements: S) where S.Element == Line {
        materialize()
        let before = storage.count
        storage.append(contentsOf: newElements)
        // Only keeps `revisions` the same length: a resize rebuilds anyway.
        revisions.append(contentsOf: repeatElement(0, count: storage.count - before))
        nextRevision &+= 1
    }

    mutating func removeFirst(_ count: Int) {
        materialize()
        storage.removeFirst(count)
        revisions.removeFirst(count)
        nextRevision &+= 1
    }

    mutating func removeLast(_ count: Int) {
        materialize()
        storage.removeLast(count)
        revisions.removeLast(count)
        nextRevision &+= 1
    }

    private func physicalIndex(_ logical: Int) -> Int {
        precondition(logical >= 0 && logical < storage.count)
        let index = head + logical
        return index < storage.count ? index : index - storage.count
    }

    private mutating func materialize() {
        guard head != 0 else { return }
        let reorderedRevisions = ContiguousArray((0..<storage.count).map { revisions[physicalIndex($0)] })
        storage = ContiguousArray(self)
        revisions = reorderedRevisions
        head = 0
    }
}

extension ScreenLines {
    /// Rows `first...last` rotated left by `amount`, storage and revisions
    /// together. Step-1 shifts (both left and right) move each element once
    /// using bitwise moves; larger steps use three reversals. An `amount` of
    /// zero or the whole range changes nothing.
    private static func rotateLeft(  // swiftlint:disable:this function_parameter_count
        _ lines: UnsafeMutableBufferPointer<Line>,
        _ revisions: UnsafeMutableBufferPointer<UInt64>,
        head: Int,
        _ first: Int,
        _ last: Int,
        by amount: Int
    ) {
        let length = last - first + 1
        guard amount > 0, amount < length, let lineBase = lines.baseAddress, let revBase = revisions.baseAddress
        else { return }
        let rows = lines.count
        if amount == 1 {
            shiftLeftByOne(lineBase, revBase, rows: rows, head: head, first: first, last: last)
            return
        }
        if amount == length - 1 {
            shiftRightByOne(lineBase, revBase, rows: rows, head: head, first: first, last: last)
            return
        }
        func reverse(_ start: Int, _ end: Int) {
            var a = head + start
            var b = head + end
            if a >= rows { a -= rows }
            if b >= rows { b -= rows }
            for _ in 0..<((end - start + 1) / 2) {
                lines.swapAt(a, b)
                revisions.swapAt(a, b)
                a += 1
                if a == rows { a = 0 }
                if b == 0 { b = rows }
                b -= 1
            }
        }
        reverse(first, first + amount - 1)
        reverse(first + amount, last)
        reverse(first, last)
    }

    private static func shiftLeftByOne(  // swiftlint:disable:this function_parameter_count
        _ lineBase: UnsafeMutablePointer<Line>,
        _ revBase: UnsafeMutablePointer<UInt64>,
        rows: Int,
        head: Int,
        first: Int,
        last: Int
    ) {
        let start = (head + first) % rows
        let end = (head + last) % rows
        let savedLine = (lineBase + start).move()
        let savedRev = revBase[start]
        if start <= end {
            let count = end - start
            if count > 0 {
                (lineBase + start).moveInitialize(from: lineBase + start + 1, count: count)
                memmove(revBase + start, revBase + start + 1, count * MemoryLayout<UInt64>.stride)
            }
        } else {
            let tailCount = rows - start - 1
            if tailCount > 0 {
                (lineBase + start).moveInitialize(from: lineBase + start + 1, count: tailCount)
                memmove(revBase + start, revBase + start + 1, tailCount * MemoryLayout<UInt64>.stride)
            }
            (lineBase + rows - 1).moveInitialize(from: lineBase, count: 1)
            revBase[rows - 1] = revBase[0]
            if end > 0 {
                lineBase.moveInitialize(from: lineBase + 1, count: end)
                memmove(revBase, revBase + 1, end * MemoryLayout<UInt64>.stride)
            }
        }
        (lineBase + end).initialize(to: savedLine)
        revBase[end] = savedRev
    }

    private static func shiftRightByOne(  // swiftlint:disable:this function_parameter_count
        _ lineBase: UnsafeMutablePointer<Line>,
        _ revBase: UnsafeMutablePointer<UInt64>,
        rows: Int,
        head: Int,
        first: Int,
        last: Int
    ) {
        let start = (head + first) % rows
        let end = (head + last) % rows
        let savedLine = (lineBase + end).move()
        let savedRev = revBase[end]
        if start <= end {
            let count = end - start
            if count > 0 {
                (lineBase + start + 1).moveInitialize(from: lineBase + start, count: count)
                memmove(revBase + start + 1, revBase + start, count * MemoryLayout<UInt64>.stride)
            }
        } else {
            if end > 0 {
                (lineBase + 1).moveInitialize(from: lineBase, count: end)
                memmove(revBase + 1, revBase, end * MemoryLayout<UInt64>.stride)
            }
            lineBase.moveInitialize(from: lineBase + rows - 1, count: 1)
            revBase[0] = revBase[rows - 1]
            let tailCount = rows - start - 1
            if tailCount > 0 {
                (lineBase + start + 1).moveInitialize(from: lineBase + start, count: tailCount)
                memmove(revBase + start + 1, revBase + start, tailCount * MemoryLayout<UInt64>.stride)
            }
        }
        (lineBase + start).initialize(to: savedLine)
        revBase[start] = savedRev
    }
}
