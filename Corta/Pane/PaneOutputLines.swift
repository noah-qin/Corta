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

/// Short-lived input for explicit reviews. A whole wrapped line belongs to
/// exactly one command or is omitted, including at the scan budget boundary.
nonisolated struct PaneOutputLines {
    let lines: [LogicalLine?]
    let hasOlderLines: Bool
    let skippedLines: Bool

    init(grid: Grid, rows: ClosedRange<Int>) {
        let last = min(rows.upperBound, grid.rows - 1)
        let limit = min(2_048, 384_000 / grid.columns)
        let earliest = max(rows.lowerBound, -grid.scrollback.count)
        let first = max(earliest, last - limit + 1)
        hasOlderLines = first > earliest
        var skipped = false
        var result: [LogicalLine?] = []
        var row = last
        while row >= first, !Task.isCancelled {
            let scan = LinkDetection.ScanLine(containing: row, in: grid)
            row = scan.rows.lowerBound - 1
            guard scan.rows.lowerBound >= first, scan.rows.upperBound <= last,
                  let line = scan.text, line.text.utf8.count <= 4_096,
                  line.text == ProgramText.clean(line.text, limit: 4_096)
            else {
                skipped = true
                result.append(nil)
                continue
            }
            result.append(line)
        }
        lines = result.reversed()
        skippedLines = skipped
    }

    /// Like workspace output search, require a retained prompt and explicit
    /// OSC 133 C/D boundaries. Never guess where a multiline command ends.
    static func markedOutput(
        of record: CommandRecord, in grid: Grid, before nextPrompt: Int? = nil
    ) -> SelectionRange? {
        let limit = grid.scrollback.totalPushed + grid.rows
        guard !grid.isAlternateScreenActive, record.endedAt != nil,
              let start = record.outputStartRow, start > record.promptRow,
              let end = record.endRow, start < end, end <= min(nextPrompt ?? limit, limit),
              let mark = grid.line(atAbsoluteRow: record.promptRow)?.mark, mark.isPrompt,
              !record.didFail || mark == .promptFailed else { return nil }
        return PaneShellIntegration.commandOutputRange(grid: grid, record: record)
    }

    static func content(of line: LogicalLine, in grid: Grid) -> SelectionContent {
        Selection.content(of: SelectionRange(
            start: .init(row: line.firstRow, column: 0),
            end: .init(row: line.lastRow, column: grid.columns - 1)), in: grid)
    }
}
