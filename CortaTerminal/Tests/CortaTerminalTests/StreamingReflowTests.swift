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

import Testing

@testable import CortaTerminal

@Suite("Streaming history reflow")
struct StreamingReflowTests {
    private func packedGrid() -> Grid {
        var terminal = Terminal(rows: 6, columns: 70, scrollbackLimit: 4_097)
        for index in 0..<4_175 {
            let text = "entry \(index) 1234567890 abcdefghijklmnopqrstuvwxyz"
            terminal.feed(Array("\u{1B}]133;A\u{7}\(text)\r\n".utf8))
        }
        terminal.compressColdScrollback()
        return terminal.grid
    }

    @Test("Widening independent rows reuses packed bytes but not stale search or compression results")
    func widening() throws {
        var grid = packedGrid()
        let original = grid.scrollback
        let chunks = original.batches.compactMap { $0.compressed?.block.chunk }
        let chunk = try #require(chunks.first)
        grid.resize(rows: 6, columns: 100)
        let after = grid.scrollback
        #expect(after.contentIdentity != original.contentIdentity)
        let resized = after.batches.compactMap { $0.compressed?.block.chunk }
        #expect(resized.first === chunk)
        #expect(after.count == original.count)
        #expect(after.totalPushed == original.totalPushed)
        #expect(after.lines == original.lines)
        let remap = try #require(grid.rowRemaps.last)
        #expect(remap.newRowOfOldRow == Array(0..<(original.count + grid.rows)))
        #expect(remap.newColumnOfOldRow.allSatisfy { $0 == 0 })
    }

    @Test("A narrow resize keeps cold history packed before returning to the reader")
    func narrowing() throws {
        var grid = packedGrid()
        let original = grid.scrollback
        grid.resize(rows: 6, columns: 25)
        let history = grid.scrollback
        #expect(history.compressedBatchCount >= history.batchCount - Scrollback.hotBatchCount - 1)
        #expect(history.count == original.count)
        let remap = try #require(grid.rowRemaps.last)
        #expect(remap.newRowOfOldRow[original.count - 1] == (original.count - 1) * 2)
        #expect(remap.map(original.totalPushed - original.count) == original.totalPushed - original.count)
        #expect(remap.map(original.totalPushed) == original.totalPushed + original.count)
        #expect(Search.find("entry 4101", in: grid).count == 1)
        #expect(Search.find("entry 101", in: grid).isEmpty)
    }

    @Test("A resize replaces the compression namespace even for a partial head and a hot tail")
    func staleCompression() throws {
        var grid = packedGrid()
        for index in 0..<320 { grid.scrollback.push(grid.line(index % 5)) }
        let job = try #require(grid.scrollback.nextCompressionWork())
        grid.resize(rows: 6, columns: 80)
        let installed = grid.scrollback.installCompression(job.compress())
        #expect(!installed)
        #expect(grid.scrollback.nextCompressionWork() != nil)
        grid.scrollback.compressColdBatches()
        #expect(!grid.scrollback.hasCompressionWork)
    }
}
