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

/// Keep the grid and records on the worker. Rows returned to the panel
/// hold only a command identity and the usual bounded excerpt.
nonisolated struct WorkspaceOutput: Sendable {
    enum Filter: String, CaseIterable, Sendable {
        case all, failed, last
    }

    struct Command: Sendable, Equatable {
        let id: Int
        let endedAt: Date
        let start: Int
        let end: Int
    }

    struct Page: Sendable {
        let lines: Search.LinePage
        var commands: [Int: Command] = [:]
    }

    let grid: Grid
    let records: CommandRecordStore

    init(_ grid: Grid, records: CommandRecordStore = .init()) {
        self.grid = grid
        self.records = records
    }

    /// History keeps command marks outside the compressed cell arena.
    private func mark(at row: Int) -> LineMark {
        let relative = row - grid.scrollback.totalPushed
        if relative < 0 { return grid.scrollback.mark(at: grid.scrollback.count + relative) }
        return relative < grid.rows ? grid.line(relative).mark : .none
    }

    /// Newer prompts replace older marks on the same row. A cleared
    /// document or an evicted prompt is never attributed to another run.
    private func commands(_ filter: Filter) -> [(rows: ClosedRange<Int>, command: Command)] {
        let base = grid.scrollback.totalPushed
        var next = base + grid.rows
        var result: [(ClosedRange<Int>, Command)] = []
        for record in records.recordsInOrder.reversed() {
            guard !Task.isCancelled, record.promptRow >= base - grid.scrollback.count else { break }
            defer { next = min(next, record.promptRow) }
            guard let endedAt = record.endedAt else { continue }
            // Without OSC 133 C a continuation of a multi-line prompt or
            // command could otherwise be copied as part of the output.
            guard let start = record.outputStartRow else {
                if filter == .last { break }
                continue
            }
            let mark = mark(at: record.promptRow)
            if let end = record.endRow, start > record.promptRow, start < end, end <= next, mark.isPrompt,
               filter != .failed || (record.didFail && mark == .promptFailed) {
                let identity = Command(id: record.id, endedAt: endedAt, start: start, end: end)
                result.append(((start - base)...(end - base - 1), identity))
            }
            if filter == .last { break }
        }
        return result
    }

    func scan(
        _ query: String, filter: Filter, cursor: Search.LineCursor?, limit: Int, shouldStop: () -> Bool
    ) -> Page {
        let outputs = commands(filter)
        let lines = Search.linePage(query, in: grid, from: cursor, limit: limit,
                                    within: filter == .all ? nil : outputs.map(\.rows), shouldStop: shouldStop)
        var page = Page(lines: lines)
        var remaining = outputs[...]
        for hit in lines.hits {
            let row = hit.rowNumber - grid.scrollback.totalPushed - 1
            while let next = remaining.first, next.rows.lowerBound > row { remaining.removeFirst() }
            if let match = remaining.first, match.rows.contains(row) {
                page.commands[hit.rowNumber] = match.command
            }
        }
        return page
    }

    func resolve(_ command: Command, hit: Search.LineHit, query: String) -> CommandRecord? {
        guard !grid.isAlternateScreenActive, let match = hit.resolve(query, in: grid),
              let output = commands(.all).first(where: { $0.command == command }),
              output.rows.contains(match.start.row), output.rows.contains(match.end.row) else { return nil }
        return records.recordsInOrder.last { $0.id == command.id && $0.endedAt == command.endedAt }
    }

    @concurrent
    func text(_ command: Command, hit: Search.LineHit, query: String) async -> String? {
        guard !Task.isCancelled, let record = resolve(command, hit: hit, query: query) else { return nil }
        return PaneShellIntegration.commandOutputText(grid: grid, record: record)
    }
}
