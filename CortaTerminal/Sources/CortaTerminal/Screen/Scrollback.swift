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

import Compression
import Foundation
import Synchronization

/// The rows that have scrolled off the top of the screen.
///
/// Rows are packed into shared arenas of up to `batchSize`, not one array
/// each — measured (`PERFORMANCE.md` §4): one array per row carried ~57 MB of
/// growth headroom plus 100k allocations' overhead at 100k 120-column lines
/// (265.7 MB against 183 MB of cells). Safe because scrollback rows are never
/// edited after the push; the live screen is not batched for that reason.
/// Eviction is O(1) per row, dropping a batch once all its rows have aged out.
///
/// Never written to disk: it routinely holds echoed credentials
/// (`SECURITY.md` §5).
public struct Scrollback: Sendable {
    public static let defaultLimit = 10_000

    public let limit: Int

    /// Capped so an arena reallocation is not a large copy; at most `limit`
    /// so a small scrollback still rotates instead of growing one arena.
    private let batchSize: Int

    struct RowSpan: Sendable {
        var start: Int32
        var length: Int32
        var ending: Line.Ending
        var wrapped: Bool { ending != .hard }
        var textCount: Int { Int(length) - (ending == .paintedMargin ? 1 : 0) }
        /// Both fit the padding after `ending`. Blanks before a continuation
        /// belong to the text, but need no cells in the packed arena.
        var mark: LineMark = .none
        var continuationBlanks: UInt16 = 0
    }

    struct Batch: Sendable {
        var id: Int
        var arena: ContiguousArray<Cell> = []
        var compressed: (block: CompressedBlock, cellCount: Int)?
        var rows: ContiguousArray<RowSpan> = []
        var attempted = false
        var rowHyperlinks: [Int: Set<HyperlinkID>] = [:]
        var rowGraphemes: [Int: Set<GraphemeID>] = [:]
        var rowUnderlineColors: [Int: Set<UInt16>] = [:]
    }

    struct ASCIIPlane: Sendable {
        var bytes: ContiguousArray<UInt8>
        var nonASCII: [[UInt32]]
        var unsupported: [Bool]
        var byteCost: Int {
            bytes.count + unsupported.count + nonASCII.count * MemoryLayout<[UInt32]>.stride
                + nonASCII.reduce(0) { $0 + $1.count * MemoryLayout<UInt32>.stride }
        }
    }

    struct ASCIIReader {
        fileprivate var id = -1
        fileprivate var plane: ASCIIPlane?
    }

    /// Shared only for immutable decoded arenas. Count AND byte limits keep
    /// very wide histories from turning a four-batch cache into a large one.
    final class Cache: Sendable {
        struct State: Sendable {
            var valid = true
            var entries: [(id: Int, cells: ContiguousArray<Cell>)] = []
            var entryBytes = 0
            var planes: [Int: ASCIIPlane] = [:]
            var planeOrder: [Int] = []
            var planeBytes = 0
        }
        static let entryLimit = 4
        static let cellByteLimit = 8 << 20
        static let planeByteLimit = 32 << 20
        static let processByteLimit = 128 << 20
        private static let retainedBytes = Mutex(0)
        let identity = UUID()
        let state = Mutex(State())

        private static func claim(_ bytes: Int) -> Bool {
            retainedBytes.withLock {
                guard bytes <= processByteLimit - $0 else { return false }
                $0 += bytes
                return true
            }
        }

        private static func release(_ bytes: Int) {
            retainedBytes.withLock { $0 -= bytes }
        }
        func cells(id: Int, decode: () -> ContiguousArray<Cell>) -> ContiguousArray<Cell> {
            if let hit = state.withLock({ locked -> ContiguousArray<Cell>? in
                guard let index = locked.entries.firstIndex(where: { $0.id == id }) else { return nil }
                let entry = locked.entries.remove(at: index)
                locked.entries.append(entry)
                return entry.cells
            }) { return hit }
            // Decode outside the cache lock; racing immutable misses are safe.
            let cells = decode()
            state.withLock { locked in
                let bytes = cells.count * MemoryLayout<Cell>.stride
                guard locked.valid, bytes <= Self.cellByteLimit else { return }
                if locked.entries.contains(where: { $0.id == id }) { return }
                while locked.entries.count >= Self.entryLimit || locked.entryBytes + bytes > Self.cellByteLimit {
                    let removed = locked.entries.removeFirst().cells.count * MemoryLayout<Cell>.stride
                    locked.entryBytes -= removed
                    Self.release(removed)
                }
                guard Self.claim(bytes) else { return }
                locked.entries.append((id, cells))
                locked.entryBytes += bytes
            }
            return cells
        }
        func plane(id: Int, build: () -> ASCIIPlane) -> ASCIIPlane {
            if let hit = state.withLock({ $0.planes[id] }) { return hit }
            let plane = build()
            state.withLock { locked in
                let bytes = plane.byteCost
                guard locked.valid, locked.planes[id] == nil, bytes <= Self.planeByteLimit else { return }
                while locked.planeBytes + bytes > Self.planeByteLimit {
                    let id = locked.planeOrder.removeFirst()
                    if let removed = locked.planes.removeValue(forKey: id) {
                        locked.planeBytes -= removed.byteCost
                        Self.release(removed.byteCost)
                    }
                }
                guard Self.claim(bytes) else { return }
                locked.planes[id] = plane
                locked.planeOrder.append(id)
                locked.planeBytes += bytes
            }
            return plane
        }
        func remove(id: Int) {
            state.withLock { locked in
                if let index = locked.entries.firstIndex(where: { $0.id == id }) {
                    let bytes = locked.entries.remove(at: index).cells.count * MemoryLayout<Cell>.stride
                    locked.entryBytes -= bytes
                    Self.release(bytes)
                }
                if let removed = locked.planes.removeValue(forKey: id) {
                    locked.planeBytes -= removed.byteCost
                    Self.release(removed.byteCost)
                }
                locked.planeOrder.removeAll { $0 == id }
            }
        }
        func invalidate() {
            state.withLock {
                Self.release($0.entryBytes + $0.planeBytes)
                $0.entryBytes = 0
                $0.planeBytes = 0
                $0.valid = false; $0.entries.removeAll()
                $0.planes.removeAll(); $0.planeOrder.removeAll(); $0.planeBytes = 0
            }
        }

        deinit { invalidate() }
    }
    var cache = Cache()
    /// First batch not yet attempted; each sealed batch is visited once.
    /// Physical index into `batches` (`batchHead <= compressionCursor`).
    var compressionCursor = 0

    /// Oldest first; dequeued by advancing `batchHead` and compacted in bulk
    /// so evicting a batch at steady state does not shift every later batch.
    var batches: ContiguousArray<Batch> = []
    var batchHead = 0

    /// Where the next compressed batch is packed (`CompressedChunk`). A
    /// reference: copies of this scrollback share it and its fill mark.
    var openChunk: CompressedChunk?

    /// Rows already evicted from the oldest (`batches.first`) batch.
    private var headSkip = 0

    public private(set) var count = 0

    /// Every line ever pushed, never decremented — what anchors track.
    /// `count` stops at `limit`, so a full ring shows no growth while rows
    /// are still being evicted.
    public private(set) var totalPushed = 0

    public init(limit: Int = defaultLimit) {
        self.limit = max(0, limit)
        self.batchSize = self.limit == 0 ? 1 : max(1, min(256, self.limit))
    }

    /// Empty, but counting on from `alreadyPushed`: a reflow rebuilds the
    /// rows, and `totalPushed` must not run backwards under anchors.
    init(limit: Int, alreadyPushed: Int) {
        self.init(limit: limit)
        totalPushed = alreadyPushed
    }

    /// Changes when retained rows are cleared or replaced, but not on append or eviction.
    public var contentIdentity: UUID { cache.identity }

    public var isEmpty: Bool { count == 0 }
    public var isFull: Bool { count == limit }

    /// Read history metadata without copying the row's cells out.
    private func span(at index: Int) -> RowSpan? {
        guard index >= 0, index < count else { return nil }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize, rowIndex = global % batchSize
        guard batchIndex < batches.count, rowIndex < batches[batchIndex].rows.count else { return nil }
        return batches[batchIndex].rows[rowIndex]
    }

    public func isWrapped(at index: Int) -> Bool { span(at: index)?.wrapped ?? false }

    /// History cells are immutable, but command status may update a mark.
    public func mark(at index: Int) -> LineMark { span(at: index)?.mark ?? .none }

    struct LineReader {
        fileprivate var id = -1
        fileprivate var cells: ContiguousArray<Cell> = []
    }
    func appendCells(
        at index: Int, reader: inout LineReader, into cells: inout [Cell]
    ) -> (wrapped: Bool, mark: LineMark) {
        let global = index + headSkip, batch = batches[batchHead + global / batchSize]
        if reader.id != batch.id { reader.cells = arena(batch, cached: false); reader.id = batch.id }
        let span = batch.rows[global % batchSize]
        cells.append(contentsOf: reader.cells[Int(span.start)..<(Int(span.start) + span.textCount)])
        if span.continuationBlanks > 0 {
            cells.append(contentsOf: repeatElement(.blank, count: Int(span.continuationBlanks)))
        }
        return (span.wrapped, span.mark)
    }

    /// Oldest first: index 0 is the line furthest back in history.
    public subscript(index: Int) -> Line {
        guard index >= 0, index < count else { return Line() }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize
        let rowIndex = global % batchSize
        guard batchIndex < batches.count, rowIndex < batches[batchIndex].rows.count else { return Line() }
        let batch = batches[batchIndex]
        let span = batch.rows[rowIndex]
        let start = Int(span.start)
        let end = start + Int(span.length)
        var line = Line(wrapped: span.wrapped, mark: span.mark, cells: arena(batch)[start..<end],
                        continuationBlanks: Int(span.continuationBlanks))
        line.ending = span.ending
        return line
    }

    /// A command's status arrives after its prompt row may have scrolled
    /// into history. An evicted row is not an error.
    public mutating func setMark(_ mark: LineMark, at index: Int) {
        guard index >= 0, index < count else { return }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize
        let rowIndex = global % batchSize
        guard batchIndex < batches.count, rowIndex < batches[batchIndex].rows.count else { return }
        batches[batchIndex].rows[rowIndex].mark = mark
    }

    /// Allocates; for dumps, not the render path.
    public var lines: [Line] {
        (0..<count).map { self[$0] }
    }

    /// With no room (`limit == 0`: the alternate screen, `scrollback = 0`)
    /// nothing is kept, but the line still counts, as one evicted at once:
    /// every absolute-row anchor (marks, command records, selection, images)
    /// then moves with the scroll exactly as it does with history.
    public mutating func push(_ line: Line) {
        push(borrowing: line)
    }

    mutating func push(borrowing line: borrowing Line) {
        guard limit > 0 else { totalPushed += 1; return }
        appendRow(line.cells[...], ending: line.ending, mark: line.mark)
    }

    /// Reflow can copy directly from one logical line.
    mutating func appendRow(_ cells: ArraySlice<Cell>, ending: Line.Ending, mark: LineMark) {
        if batchHead >= batches.count || batches[batches.count - 1].rows.count >= batchSize {
            var batch = Batch(id: totalPushed)
            if batchHead < batches.count {
                batch.arena.reserveCapacity(batches[batches.count - 1].arena.count)
            }
            batch.rows.reserveCapacity(batchSize)
            batches.append(batch)
        }
        let tailIndex = batches.count - 1
        batches[tailIndex].append(cells: cells, ending: ending, mark: mark)

        totalPushed += 1
        if count < limit {
            count += 1
        } else {
            headSkip += 1
            if headSkip >= batches[batchHead].rows.count {
                cache.remove(id: batches[batchHead].id)
                batches[batchHead] = Batch(id: -1)
                batchHead += 1
                if compressionCursor < batchHead { compressionCursor = batchHead }
                if batchHead >= 64, batchHead * 2 >= batches.count {
                    batches.removeFirst(batchHead)
                    compressionCursor = max(0, compressionCursor - batchHead)
                    batchHead = 0
                }
                headSkip = 0
            }
        }
    }

    /// For tests: the FIFO must stay bounded.
    var batchCount: Int { batches.count - batchHead }

    public mutating func removeAll() {
        cache.invalidate()
        cache = Cache()
        batches.removeAll(keepingCapacity: true)
        batchHead = 0
        openChunk = nil
        compressionCursor = 0
        headSkip = 0
        count = 0
    }
}

// MARK: - Reading stored rows

extension Scrollback {
    /// `cached: false` for a one-pass sweep (reflow), which would only push
    /// the hot batches out of the shared cache.
    func arena(_ batch: Batch, cached: Bool = true) -> ContiguousArray<Cell> {
        guard let compressed = batch.compressed else { return batch.arena }
        let decode = {
            var cells = ContiguousArray<Cell>(repeating: .blank, count: compressed.cellCount)
            let decoded = cells.withUnsafeMutableBytes { dst in compressed.block.withUnsafeBytes { src in
                compression_decode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self),
                    dst.count, src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count, nil, COMPRESSION_LZ4)
            } }
            precondition(
                decoded == compressed.cellCount * MemoryLayout<Cell>.stride, "invalid internal scrollback block")
            return cells
        }
        return cached ? cache.cells(id: batch.id, decode: decode) : decode()
    }

    /// One byte per stored cell, with distinct Unicode/spacer sentinels.
    /// Row metadata preserves Unicode fallback and original column positions.
    func appendASCIIRow(
        at index: Int, documentRow: Int, into line: inout Grid.ASCIILine,
        reader: inout ASCIIReader, nonASCIIIsOpaque: (UInt32) -> Bool
    ) -> Bool {
        guard index >= 0, index < count else { return false }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize
        let batch = batches[batchIndex]
        let rowIndex = global % batchSize
        let plane = plane(forBatchIndex: batchIndex, batch: batch, reader: &reader)
        guard !plane.unsupported[rowIndex], plane.nonASCII[rowIndex].allSatisfy(nonASCIIIsOpaque) else { return false }
        let span = batch.rows[rowIndex]
        for column in 0..<span.textCount {
            let byte = plane.bytes[Int(span.start) + column]
            if byte == 0x81 { continue }
            line.append(byte, row: Int32(documentRow), column: Int32(column))
        }
        for offset in 0..<Int32(span.continuationBlanks) {
            line.append(0x20, row: Int32(documentRow), column: span.length + offset)
        }
        return true
    }

    /// The row's distinct non-ASCII scalars, or nil when it holds a grapheme
    /// cluster (which the plane cannot describe) or is not in history. Lets a
    /// search rule a row out without reading its cells.
    func nonASCIIScalars(at index: Int, reader: inout ASCIIReader) -> [UInt32]? {
        guard index >= 0, index < count else { return nil }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize
        let batch = batches[batchIndex]
        let rowIndex = global % batchSize
        let plane = plane(forBatchIndex: batchIndex, batch: batch, reader: &reader)
        return plane.unsupported[rowIndex] ? nil : plane.nonASCII[rowIndex]
    }

    private func plane(forBatchIndex batchIndex: Int, batch: Batch, reader: inout ASCIIReader) -> ASCIIPlane {
        let build = { asciiPlane(of: batch) }
        if reader.id == batch.id, let cached = reader.plane { return cached }
        let plane = batchIndex == batches.count - 1 ? build() : cache.plane(id: batch.id, build: build)
        reader.id = batch.id
        reader.plane = plane
        return plane
    }

    /// A batch as one byte per stored cell: ASCII as itself, a wide pair's
    /// spacer as 0x81, anything else as 0x80, with each row's distinct
    /// non-ASCII scalars and whether it holds a grapheme cluster.
    private func asciiPlane(of batch: Batch) -> ASCIIPlane {
        let cells = arena(batch)
        var bytes = ContiguousArray<UInt8>(repeating: 0x80, count: cells.count)
        var nonASCII = [[UInt32]](repeating: [], count: batch.rows.count)
        var unsupported = [Bool](repeating: false, count: batch.rows.count)
        // Borrow once: the plane and immutable arena cannot resize in
        // this scope, so per-cell COW/exclusivity checks are unnecessary.
        bytes.withUnsafeMutableBufferPointer { output in
            cells.withUnsafeBufferPointer { source in
                for (r, span) in batch.rows.enumerated() {
                    for offset in Int(span.start)..<(Int(span.start) + Int(span.length)) {
                        let cell = source[offset]
                        if cell.attributes.contains(.wideSpacer) { output[offset] = 0x81; continue }
                        if !cell.grapheme.isNone { unsupported[r] = true }
                        if cell.scalar < 0x80 {
                            output[offset] = UInt8(cell.scalar)
                        } else if !nonASCII[r].contains(cell.scalar) {
                            nonASCII[r].append(cell.scalar)
                        }
                    }
                }
            }
        }
        return ASCIIPlane(bytes: bytes, nonASCII: nonASCII, unsupported: unsupported)
    }

    func liveUnderlineColorIDs() -> Set<UInt16> {
        liveIDs(rows: \.rowUnderlineColors) { $0.underlineColorID == 0 ? nil : $0.underlineColorID }
    }

    func liveHyperlinkIDs() -> Set<HyperlinkID> {
        liveIDs(rows: \.rowHyperlinks) { $0.hyperlink.isNone ? nil : $0.hyperlink }
    }
    func liveGraphemeIDs() -> Set<GraphemeID> {
        liveIDs(rows: \.rowGraphemes) { $0.grapheme.isNone ? nil : $0.grapheme }
    }

    /// Ids still referenced by retained rows: scanned in an arena, read
    /// from the per-row index a compressed batch kept, skipping evicted rows.
    private func liveIDs<ID: Hashable>(
        rows perRow: KeyPath<Batch, [Int: Set<ID>]>, cell id: (Cell) -> ID?
    ) -> Set<ID> {
        var ids: Set<ID> = []
        for (index, batch) in batches[batchHead...].enumerated() {
            let first = index == 0 ? headSkip : 0
            if batch.compressed == nil {
                for row in batch.rows.dropFirst(first) {
                    for cell in batch.arena[Int(row.start)..<(Int(row.start) + Int(row.length))] {
                        if let live = id(cell) { ids.insert(live) }
                    }
                }
            } else {
                for (row, live) in batch[keyPath: perRow] where row >= first { ids.formUnion(live) }
            }
        }
        return ids
    }
}

extension Scrollback {
    /// Borrow one packed history row without expanding row and column arrays
    /// for every byte. Only the simple case has column == offset. Even a
    /// lone wide spacer must take the position-aware path.
    func plainASCIIRow(at index: Int, reader: inout ASCIIReader) -> (ContiguousArray<UInt8>, Range<Int>)? {
        guard index >= 0, index < count else { return nil }
        let global = index + headSkip
        let batchIndex = batchHead + global / batchSize
        let batch = batches[batchIndex]
        let row = global % batchSize
        let plane = plane(forBatchIndex: batchIndex, batch: batch, reader: &reader)
        guard !plane.unsupported[row], plane.nonASCII[row].isEmpty else { return nil }
        let span = batch.rows[row]
        let start = Int(span.start)
        var end = start + Int(span.length)
        while end > start && plane.bytes[end - 1] == 0x20 { end -= 1 }
        guard !plane.bytes[start..<end].contains(0x81) else { return nil }
        return (plane.bytes, start..<end)
    }

    /// A wider reflow can leave fewer history rows. Keep the absolute
    /// counter monotonic. Batch ids are opaque cache keys, never coordinates.
    mutating func finishReflow(minimumPushed: Int) {
        totalPushed = max(totalPushed, minimumPushed)
    }

    /// Sum a lower bound on the number of rows in this complete prefix
    /// without decompressing it. A one-column terminal demotes wide pairs.
    func reflowPlan(end: Int, width: Int) -> (unchanged: Bool, skip: Int) {
        var fits = end == count
        var minimum = 0
        var length = 0
        for index in headSkip..<(headSkip + end) {
            let row = batches[batchHead + index / batchSize].rows[index % batchSize]
            if row.wrapped || row.length > width { fits = false }
            // If the continuation was erased, a painted margin (or an
            // oversized synthetic row) can hide a run of trimmable spaces.
            // Only count cells guaranteed to survive the chain's final trim.
            if row.ending != .paintedMargin && row.continuationBlanks != .max {
                length += Int(row.length)
            }
            if row.wrapped { continue }
            minimum += width == 1 ? 1 : max(1, (length + width - 1) / width)
            length = 0
        }
        return (fits, max(0, minimum - limit))
    }
}
