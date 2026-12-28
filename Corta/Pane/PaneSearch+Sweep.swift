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

/// The scan itself: pure and `nonisolated`, run by the debounced sweep tasks.
extension PaneSearch {
    struct PlainSearchHistory: Sendable {
        let query: String
        let caseSensitive: Bool
        let identity: UUID
        let totalPushed: Int
        let oldestRow: Int
        let firstLiveRow: Int
        let matches: [SelectionRange]
    }

    /// Leave the main actor without losing the typing task's cancellation.
    @concurrent
    static func scanQuery(
        _ query: String, in grid: Grid, caseSensitive: Bool, regex: Bool,
        timeBudget: Duration, gate: (@Sendable () -> Void)? = nil
    ) async -> SweepOutcome {
        gate?()
        return sweep(query, in: grid, caseSensitive: caseSensitive, regex: regex, timeBudget: timeBudget)
    }

    /// One sweep in either mode, pure and `nonisolated` for all
    /// search tasks. `timeBudget` is `Search.regexTimeBudget` except for a
    /// test that needs a deterministic timeout.
    nonisolated static func sweep(
        _ query: String, in grid: Grid, caseSensitive: Bool, regex: Bool,
        maxMatches: Int = Search.defaultMatchLimit,
        timeBudget: Duration = Search.regexTimeBudget, from resumeRow: Int? = nil,
        downToRow: Int? = nil, plainHistory: PlainSearchHistory? = nil
    ) -> SweepOutcome {
        guard regex else {
            return sweepPlain(query, in: grid, caseSensitive: caseSensitive,
                maxMatches: maxMatches, history: plainHistory)
        }
        // An invalid or catastrophic-backtracking pattern is its own state, not
        // "no results": the search never ran.
        guard Search.isValidRegex(query, caseSensitive: caseSensitive) else {
            return SweepOutcome(matches: [], status: .invalidPattern)
        }
        guard !Search.isCatastrophic(query) else {
            return SweepOutcome(matches: [], status: .patternTooSlow)
        }
        let result = Search.findRegex(
            query, in: grid, caseSensitive: caseSensitive,
            maxMatches: maxMatches, timeBudget: timeBudget, from: resumeRow, downToRow: downToRow,
            shouldStop: { Task.isCancelled })
        return SweepOutcome(
            matches: result.matches,
            status: (result.isIncomplete || result.matches.count >= maxMatches) ? .incomplete : .complete,
            resumeRow: result.resumeRow,
            unsearchedLines: result.unsearchedLines)
    }

    private nonisolated static func sweepPlain(
        _ query: String, in grid: Grid, caseSensitive: Bool, maxMatches: Int, history: PlainSearchHistory?
    ) -> SweepOutcome {
        let scrollback = grid.scrollback
        let oldest = grid.documentRowRange.lowerBound
        let firstLive = grid.firstLiveLogicalRow

        func scan(from last: Int? = nil, downTo first: Int? = nil, limit: Int) -> [SelectionRange] {
            Search.find(query, in: grid, caseSensitive: caseSensitive,
                maxMatches: limit, from: last, downToRow: first, shouldStop: { Task.isCancelled })
        }

        var matches: [SelectionRange]
        if let history, history.query == query, history.caseSensitive == caseSensitive,
            history.identity == scrollback.contentIdentity, history.totalPushed <= scrollback.totalPushed
        {
            // Re-read the previously live region, including any wrap chain
            // that reached it. Earlier complete logical lines are immutable.
            let growth = scrollback.totalPushed - history.totalPushed
            let firstChanged = max(oldest, min(firstLive, history.firstLiveRow - growth))
            let oldestChanged = oldest > history.oldestRow - growth ? grid.oldestLogicalLineEnd : oldest - 1
            if oldestChanged >= firstChanged {
                matches = scan(limit: maxMatches)
            } else {
                let fresh = scan(downTo: firstChanged, limit: maxMatches)
                let retained = history.matches.lazy
                    .filter { $0.start.row - growth > oldestChanged && $0.end.row - growth < firstChanged }
                    .map { $0.reanchored(from: history.totalPushed, to: scrollback.totalPushed) }
                let older = retained.suffix(maxMatches - fresh.count)
                let room = maxMatches - fresh.count - older.count
                matches = oldestChanged >= oldest && room > 0
                    ? scan(from: oldestChanged, downTo: oldest, limit: room) : []
                matches.append(contentsOf: older)
                matches.append(contentsOf: fresh)
            }
        } else {
            matches = scan(limit: maxMatches)
        }
        var outcome = SweepOutcome(matches: matches, status: matches.count >= maxMatches ? .incomplete : .complete)
        // A capped sweep doesn't know what was further back if matches later disappear.
        if case .complete = outcome.status, !Task.isCancelled {
            outcome.plainHistory = PlainSearchHistory(query: query, caseSensitive: caseSensitive,
                identity: scrollback.contentIdentity, totalPushed: scrollback.totalPushed,
                oldestRow: oldest, firstLiveRow: firstLive,
                matches: matches)
        }
        return outcome
    }

    /// Prefer the same cell, then the nearest row and column. Equal distances
    /// keep the first match in document order.
    nonisolated static func index(
        closestTo anchor: SelectionPoint?, in matches: [SelectionRange], totalPushed: Int
    ) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let anchor else { return matches.count - 1 }
        var best = 0
        var bestDistance = (Int.max, Int.max)
        for (index, match) in matches.enumerated() {
            let row = ScrollbackCoordinates.absoluteRow(match.start.row, totalPushed: totalPushed)
            let distance = (abs(row - anchor.row), abs(match.start.column - anchor.column))
            if distance == (0, 0) { return index }
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }
}
