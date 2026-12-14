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
import Foundation

nonisolated struct AgentPanePayload {
    let sourceName: String
    private let sourceFields: [String]
    let fencedBody: String

    var text: String {
        "[\(sourceFields.joined(separator: " · "))]\n" + fencedBody
    }

    // Each field is optional provenance from the source snapshot.
    // swiftlint:disable:next function_parameter_count
    static func make(
        text: String, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        var body = Body()
        body.append(text)
        return make(body: body.rendered(), paneName: paneName, host: host, directory: directory,
                    command: command, exitStatus: exitStatus)
    }

    // swiftlint:disable:next function_parameter_count
    static func make(
        range: SelectionRange, in grid: Grid, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        guard let body = selectionText(of: range, in: grid) else { return nil }
        return make(body: body, paneName: paneName, host: host, directory: directory,
                    command: command, exitStatus: exitStatus)
    }

    /// The same bytes `Selection.forEachTextFragment` plus `Body` would keep.
    /// Rows strictly between the head and tail windows are counted, not copied.
    private static func selectionText(of range: SelectionRange, in grid: Grid) -> String? {
        guard range.start <= range.end else { return nil }
        let first = range.start.row
        let last = range.end.row
        guard first <= last else { return nil }
        var head: [UInt8] = []
        var headLast = first - 1
        var row = first
        while row <= last, head.count < Body.headLimit {
            if Task.isCancelled { return nil }
            head.append(contentsOf: rowBytes(row, range: range, grid: grid).stored)
            headLast = row
            row += 1
        }
        if headLast == last { return Body.rendered(storing: head) }
        var tailPieces: [[UInt8]] = []
        var tailCount = 0
        var tailFirst = last + 1
        var back = last
        while back > headLast, tailCount < Body.tailLimit + 1 {
            if Task.isCancelled { return nil }
            let bytes = rowBytes(back, range: range, grid: grid).stored
            tailPieces.append(bytes)
            tailCount += bytes.count
            tailFirst = back
            back -= 1
        }
        var tail = [UInt8]()
        tail.reserveCapacity(tailCount)
        for piece in tailPieces.reversed() { tail.append(contentsOf: piece) }
        // The rows after the head did not fill the tail window, so nothing
        // sits unread between them.
        if tailFirst <= headLast + 1 || tail.count < Body.tailLimit + 1 {
            head.append(contentsOf: tail)
            return Body.rendered(storing: head)
        }
        // `head` and `tail` already include the overflow past each window.
        // Only the rows never read are added here.
        guard let middle = countRows((headLast + 1)..<tailFirst, range: range, grid: grid) else { return nil }
        let headPrefix = Array(head.prefix(Body.headLimit))
        let tailBoundary = Array(tail.suffix(Body.tailLimit + 1))
        return Body.render(
            prefix: headPrefix, suffix: tailBoundary,
            byteCount: head.count + middle.bytes + tail.count,
            newlines: newlineCount(head) + middle.newlines + newlineCount(tail))
    }

    private static func countRows(
        _ rows: Range<Int>, range: SelectionRange, grid: Grid
    ) -> (bytes: Int, newlines: Int)? {
        var middleBytes = 0
        var middleNewlines = 0
        for middle in rows {
            if Task.isCancelled { return nil }
            let counted = rowBytes(middle, range: range, grid: grid, store: false)
            middleBytes += counted.count
            middleNewlines += counted.newlines
        }
        return (middleBytes, middleNewlines)
    }

    private static func rowBytes(
        _ row: Int, range: SelectionRange, grid: Grid, store: Bool = true
    ) -> RowBytes {
        var writer = RowBytes(store: store)
        let line = grid.documentLine(row)
        let firstColumn = row == range.start.row ? max(0, range.start.column) : 0
        let lastColumn = row == range.end.row ? min(range.end.column, grid.columns - 1) : grid.columns - 1
        let last = row == range.end.row
        let continues = !last && line.wrapped
        if firstColumn <= lastColumn {
            let cells = line.cells
            let trimming = !continues
            for column in firstColumn...lastColumn {
                let cell = column < cells.count ? cells[column] : .blank
                if cell.attributes.contains(.wideSpacer) { continue }
                if let cluster = grid.graphemes.scalars(for: cell.grapheme) {
                    for raw in cluster {
                        if let scalar = Unicode.Scalar(raw) { writer.emit(scalar, trimming: trimming) }
                    }
                } else if let scalar = Unicode.Scalar(cell.scalar) {
                    writer.emit(scalar, trimming: trimming)
                }
            }
        }
        writer.finish(trimming: !continues, newline: !continues && !last)
        return writer
    }

    private static func newlineCount(_ bytes: [UInt8]) -> Int {
        bytes.count(where: { $0 == 10 })
    }

    // swiftlint:disable:next function_parameter_count
    private static func make(
        body: String?, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        guard let body else { return nil }
        func field(_ value: String?, limit: Int = 1024) -> String? {
            guard let value else { return nil }
            // Bound the input before normalizing line breaks in a grid-sourced field.
            let singleLine = String(value.unicodeScalars.prefix(limit).map {
                CharacterSet.newlines.contains($0) || $0.value == 9 ? " " : String($0)
            }.joined())
            let cleaned = ProgramText.clean(singleLine, limit: limit)
                .trimmingCharacters(in: .whitespaces)
            return cleaned.isEmpty ? nil : cleaned
        }

        let sourceName = field(paneName) ?? "Terminal"
        let parts = [
            "from " + sourceName, field(host).map { "host " + $0 }, field(directory),
            field(command, limit: 200).map { "$ " + $0 }, exitStatus.map { "exit \($0)" },
        ].compactMap { $0 }
        var consecutive = 0
        var longest = 2
        for byte in body.utf8 {
            consecutive = byte == 96 ? consecutive + 1 : 0
            longest = max(longest, consecutive)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let separator = body.hasSuffix("\n") ? "" : "\n"
        return Self(sourceName: sourceName, sourceFields: parts, fencedBody: "\(fence)\n\(body)\(separator)\(fence)")
    }

    private struct Body {
        // fileprivate: the row window in `selectionText` reads these limits.
        // `private` would stop at `Body`.
        fileprivate static let headLimit = 8 * 1024
        fileprivate static let tailLimit = 24 * 1024
        fileprivate static let bodyLimit = headLimit + tailLimit

        private var prefix: [UInt8] = []
        private var suffix: [UInt8] = []
        private var byteCount = 0
        private var newlines = 0

        mutating func append(_ fragment: String) {
            for scalar in fragment.unicodeScalars {
                let value = scalar.value
                if value < 127 {
                    guard value >= 32 || value == 9 || value == 10 else { continue }
                    appendByte(UInt8(value))
                } else if value >= 160, !ConcealingScalars.contains(value) {
                    for byte in scalar.utf8 { appendByte(byte) }
                }
            }
        }

        /// Every filtered byte, in order. Used when the selection was read whole.
        static func rendered(storing bytes: [UInt8]) -> String? {
            var body = Body()
            for byte in bytes { body.appendByte(byte) }
            return body.rendered()
        }

        static func render(prefix: [UInt8], suffix: [UInt8], byteCount: Int, newlines: Int) -> String? {
            guard byteCount > 0 else { return nil }
            guard byteCount > bodyLimit, suffix.count > tailLimit else {
                return String(decoding: prefix, as: UTF8.self)
            }
            let headEnd = prefix.lastIndex(of: 10).map { $0 + 1 } ?? 0
            let tailStart = suffix.count - tailLimit
            let tailEndOfOmission = suffix[tailStart - 1] == 10
                ? tailStart : suffix[tailStart...].firstIndex(of: 10).map { $0 + 1 } ?? suffix.count
            let head = prefix[..<headEnd]
            let tail = suffix[tailEndOfOmission...]
            let partial = tail.isEmpty && suffix.last != 10 ? 1 : 0
            let omittedLines = newlines - head.count(where: { $0 == 10 }) - tail.count(where: { $0 == 10 }) + partial
            let omittedBytes = byteCount - head.count - tail.count
            let label = omittedLines == 1 ? "line" : "lines"
            return String(decoding: head, as: UTF8.self)
                + "[… \(omittedLines) \(label) (\(omittedBytes) bytes) omitted …]\n"
                + String(decoding: tail, as: UTF8.self)
        }

        private mutating func appendByte(_ byte: UInt8) {
            byteCount += 1
            if byte == 10 { newlines += 1 }
            if byteCount <= Self.bodyLimit {
                prefix.append(byte)
                return
            }
            if suffix.isEmpty {
                suffix = Array(prefix.suffix(Self.tailLimit + 1))
                prefix.removeLast(prefix.count - Self.headLimit)
            }
            // Compact in chunks; retain the byte before the tail window so a
            // line beginning at exactly the window's start survives.
            if suffix.count == 2 * Self.tailLimit {
                suffix.removeFirst(suffix.count - Self.tailLimit - 1)
            }
            suffix.append(byte)
        }

        func rendered() -> String? {
            Self.render(prefix: prefix, suffix: suffix, byteCount: byteCount, newlines: newlines)
        }
    }

    /// One selected row, filtered the way `Body.append` filters a fragment.
    private struct RowBytes {
        var stored: [UInt8] = []
        var count = 0
        var newlines = 0
        var pendingSpaces = 0
        let store: Bool

        mutating func emit(_ scalar: Unicode.Scalar, trimming: Bool) {
            if trimming, scalar.value == 32 {
                pendingSpaces += 1
            } else {
                flushSpaces()
                append(scalar)
            }
        }

        mutating func finish(trimming: Bool, newline: Bool) {
            if trimming { pendingSpaces = 0 } else { flushSpaces() }
            if newline, let lineBreak = Unicode.Scalar(10) { append(lineBreak) }
        }

        private mutating func flushSpaces() {
            let spaces = pendingSpaces
            pendingSpaces = 0
            guard spaces > 0 else { return }
            count += spaces
            if store { stored.append(contentsOf: repeatElement(UInt8(32), count: spaces)) }
        }

        private mutating func append(_ scalar: Unicode.Scalar) {
            let value = scalar.value
            if value < 127 {
                guard value >= 32 || value == 9 || value == 10 else { return }
                count += 1
                if value == 10 { newlines += 1 }
                if store { stored.append(UInt8(value)) }
                return
            }
            guard value >= 160, !ConcealingScalars.contains(value) else { return }
            let utf8 = Array(scalar.utf8)
            count += utf8.count
            if store { stored.append(contentsOf: utf8) }
        }
    }
}
