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

extension Grid {
    /// Streams completed logical lines into packed history. Only the
    /// unresolved screen suffix and the current chain need live Line arrays.
    struct ReflowDocument {
        let end: Int
        let skip: Int
        var history: Scrollback
        var rowMap: [Int] = []
        var columnMap: [Int] = []
        var pushed = 0
        var tail: [Line] = []
        var cursor = Cursor()
        var pending = false

        init(history source: Scrollback, end: Int, width: Int, rowCount: Int) {
            self.end = end
            let plan = source.reflowPlan(end: end, width: width)
            skip = plan.skip
            if plan.unchanged && end > 0 {
                history = source
                // Compressed chunks stay shared, query and compression
                // identities must change even when only the screen moved.
                history.cache = Scrollback.Cache()
                pushed = end
                rowMap = Array(0..<end)
                columnMap = Array(repeating: 0, count: end)
            } else {
                history = Scrollback(limit: source.limit, alreadyPushed: source.totalPushed - source.count + skip)
            }
            rowMap.reserveCapacity(rowCount)
            columnMap.reserveCapacity(rowCount)
            tail.reserveCapacity(rowCount - end)
        }

        /// Copy a narrow line in slices without allocating a Line per
        /// slice. The general packer handles wide pairs and wrapped chains.
        mutating func appendNarrow(_ cells: [Cell], width: Int, mark: LineMark) -> Bool {
            guard !cells.contains(where: { !$0.attributes.isDisjoint(with: .widePair) }) else { return false }
            rowMap.append(pushed)
            columnMap.append(0)
            var start = 0
            repeat {
                let next = min(cells.count, start + width)
                if pushed >= skip {
                    var last = next
                    while last > start && cells[last - 1].isBlank { last -= 1 }
                    history.appendRow(cells[start..<last], wrapped: next < cells.count, mark: start == 0 ? mark : .none)
                    compressIfNeeded()
                }
                start = next
                pushed += 1
            } while start < cells.count
            return true
        }

        mutating func recordStarts(of wrapped: inout Wrapped, marks: [LineMark]) {
            for (offset, start) in wrapped.starts.enumerated() {
                rowMap.append(pushed + tail.count + start.row)
                columnMap.append(start.column)
                let mark = marks[offset]
                guard mark != .none else { continue }
                let existing = wrapped.rows[start.row].mark
                if existing == .none || (mark.isPrompt && !existing.isPrompt) {
                    wrapped.rows[start.row].mark = mark
                }
            }
        }

        mutating func append(_ row: Line) {
            if pushed >= skip {
                history.push(row)
                compressIfNeeded()
            }
            pushed += 1
        }

        /// Avoid materialising an entire uncompressed history before the
        /// background compressor gets its first turn. Keep a hot tail.
        private mutating func compressIfNeeded() {
            if pushed.isMultiple(of: 256) { history.compressColdBatches() }
        }
    }
}
