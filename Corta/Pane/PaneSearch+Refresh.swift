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

import AppKit
import CortaTerminal

/// Dropping results the grid no longer holds, continuing a regex sweep that
/// ran out of time (and the bar's text for it), and the toggles, which start
/// a sweep over.
extension PaneSearch {
    /// Captures grid and query provenance so a continued regex sweep never
    /// applies stale matches onto cleared, resized, scrolled, or switched content.
    struct SweepGridState: Sendable {
        let contentIdentity: UUID
        let columns: Int
        let totalPushed: Int
        let oldestRow: Int
        let firstLiveRow: Int
        let sessionID: UUID?
        let query: String
        let caseSensitive: Bool
        let regex: Bool

        nonisolated init(
            grid: Grid, sessionID: UUID?, query: String, caseSensitive: Bool, regex: Bool
        ) {
            contentIdentity = grid.scrollback.contentIdentity
            columns = grid.columns
            totalPushed = grid.scrollback.totalPushed
            oldestRow = grid.documentRowRange.lowerBound
            firstLiveRow = grid.firstLiveLogicalRow
            self.sessionID = sessionID
            self.query = query
            self.caseSensitive = caseSensitive
            self.regex = regex
        }
    }

    /// Output-triggered refresh from the output-batch stage. Never scrolls, so the
    /// viewport stays on the match the user is reading.
    func scheduleBackgroundRefresh() {
        guard bar != nil, let searchField = field, !searchField.stringValue.isEmpty,
            !continuedSweep, !isComposingText
        else { return }
        guard task == nil else {
            needsRefresh = true
            return
        }
        guard !holdForRefreshPacing() else { return }
        guard let grid = host?.snapshot() else { return }
        let sessionID = host?.searchSessionID
        generation &+= 1
        let generation = self.generation
        let query = searchField.stringValue
        let caseSensitive = self.caseSensitive
        let regex = self.regex
        let timeBudget = regexTimeBudget
        let gate = sweepGate
        let history = plainSearchHistory
        let gridState = SweepGridState(
            grid: grid, sessionID: sessionID, query: query,
            caseSensitive: caseSensitive, regex: regex)
        task = Task.detached(priority: .utility) { [weak self, weak searchField] in
            gate?()
            var outcome = Self.sweep(
                query, in: grid, caseSensitive: caseSensitive, regex: regex,
                timeBudget: timeBudget, plainHistory: history)
            outcome.gridState = gridState
            await MainActor.run { [weak self, weak searchField] in
                self?.finishRefreshSweep(
                    outcome, generation: generation, field: searchField, state: gridState)
            }
        }
    }

    private func holdForRefreshPacing() -> Bool {
        guard let landed = lastSweepLanded else { return false }
        let elapsed = landed.duration(to: .now)
        guard elapsed < Self.refreshPacing else { return false }
        needsRefresh = true
        guard pacingWake == nil else { return true }
        pacingWake = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.refreshPacing - elapsed)
            guard let self, !Task.isCancelled else { return }
            self.pacingWake = nil
            guard self.needsRefresh else { return }
            self.needsRefresh = false
            self.scheduleBackgroundRefresh()
        }
        return true
    }

    private func finishRefreshSweep(
        _ outcome: SweepOutcome, generation: Int, field searchField: NSTextField?,
        state: SweepGridState
    ) {
        guard !Task.isCancelled, self.generation == generation,
            let searchField, searchField === field,
            searchField.stringValue == state.query,
            caseSensitive == state.caseSensitive,
            regex == state.regex,
            host?.searchSessionID == state.sessionID
        else {
            if self.generation == generation { task = nil }
            return
        }
        applyResults(outcome, generation: generation, scrollsToMatch: false, totalPushed: state.totalPushed)
    }

    func invalidateResults(preservingAnchor: Bool = false) {
        if !preservingAnchor {
            reflowMatch = nil
        } else if let index = currentMatchIndex, matches.indices.contains(index),
                  case .complete = status, !matchesTruncated {
            reflowMatch = (index, matches.count)
        }
        cancelPendingSearch()
        lastSweepLanded = nil
        plainSearchHistory = nil
        clearOlderSearch()
        continuedSweep = false
        setMatches([], totalPushed: 0)
        matchesTruncated = false
        currentMatchIndex = nil
        if !preservingAnchor { currentMatchAnchor = nil }
        status = .complete
        host?.invalidateDisplay()
        guard bar != nil else { return }
        barModel.countText = ""
        placeClearOfContent()
        scheduleBackgroundRefresh()
    }

    struct PendingOlderSearch: Sendable {
        var matches: [SelectionRange]
        var unsearchedLines: Int
        var resumeRow: Int
        var state: SweepGridState
    }

    func noteOlderSearch(_ outcome: SweepOutcome, totalPushed: Int) {
        guard let resumeRow = outcome.resumeRow else {
            clearOlderSearch()
            return
        }
        let state: SweepGridState
        if let provided = outcome.gridState {
            state = provided
        } else if let grid = host?.snapshot() {
            state = SweepGridState(
                grid: grid, sessionID: host?.searchSessionID,
                query: field?.stringValue ?? "",
                caseSensitive: caseSensitive, regex: regex)
        } else {
            clearOlderSearch()
            return
        }
        olderSearch = PendingOlderSearch(
            matches: outcome.matches, unsearchedLines: outcome.unsearchedLines,
            resumeRow: resumeRow, state: state)
        barModel.canSearchOlder = true
    }

    /// "Search older lines": one more bounded regex sweep sharing a single
    /// deadline and match cap across the mutable top region, immutable retained
    /// matches, and older history slice.
    func searchOlderLines() {
        guard let older = olderSearch, let searchField = field, bar != nil, !isComposingText,
            let grid = host?.snapshot()
        else { return }
        let sessionID = host?.searchSessionID
        let query = searchField.stringValue
        let caseSensitive = self.caseSensitive
        let regex = self.regex
        cancelPendingSearch()
        clearOlderSearch()
        guard older.state.sessionID == sessionID, older.state.query == query,
            older.state.caseSensitive == caseSensitive, older.state.regex == regex, regex
        else { return }

        continuedSweep = true
        let generation = self.generation
        let timeBudget = regexTimeBudget
        let gate = sweepGate
        let totalPushed = grid.scrollback.totalPushed
        let currentState = SweepGridState(
            grid: grid, sessionID: sessionID, query: query,
            caseSensitive: caseSensitive, regex: regex)

        task = Task.detached(priority: .userInitiated) { [weak self, weak searchField] in
            gate?()
            var outcome = Self.continueOlderRegex(
                older: older, query: query, in: grid,
                caseSensitive: caseSensitive, timeBudget: timeBudget)
            outcome.gridState = currentState
            let hadPrior = !outcome.matches.isEmpty
            await MainActor.run { [weak self, weak searchField] in
                guard let self, !Task.isCancelled, self.generation == generation,
                    let searchField, searchField === self.field,
                    searchField.stringValue == query,
                    self.caseSensitive == caseSensitive,
                    self.regex == regex,
                    self.host?.searchSessionID == sessionID
                else {
                    if let self, self.generation == generation { self.task = nil }
                    return
                }
                self.applyResults(
                    outcome, generation: generation,
                    scrollsToMatch: self.matches.isEmpty && hadPrior,
                    totalPushed: totalPushed)
            }
        }
    }

    private nonisolated static func continueOlderRegex(
        older: PendingOlderSearch, query: String, in grid: Grid,
        caseSensitive: Bool, timeBudget: Duration
    ) -> SweepOutcome {
        let totalPushed = grid.scrollback.totalPushed
        let sameProvenance = grid.scrollback.contentIdentity == older.state.contentIdentity
            && grid.columns == older.state.columns
            && totalPushed >= older.state.totalPushed
        let oldest = grid.documentRowRange.lowerBound
        let growth = sameProvenance ? ScrollbackCoordinates.growth(from: older.state.totalPushed, to: totalPushed) : 0
        let firstChanged = max(oldest, min(grid.firstLiveLogicalRow, older.state.firstLiveRow - growth))
        let oldestChanged = oldest > older.state.oldestRow - growth ? grid.oldestLogicalLineEnd : oldest - 1
        let resumeRow = older.resumeRow - growth
        let wrappedResume = resumeRow >= oldest && grid.documentLine(resumeRow).wrapped
        guard sameProvenance, resumeRow < firstChanged, oldestChanged < firstChanged, !wrappedResume else {
            return sweep(
                query, in: grid, caseSensitive: caseSensitive, regex: true,
                maxMatches: Search.defaultMatchLimit, timeBudget: timeBudget, from: nil)
        }
        return mergeOlderRegexWindow(
            older: older, in: grid, timeBudget: timeBudget, growth: growth,
            bounds: OlderRegexBounds(
                oldestChanged: oldestChanged, firstChanged: firstChanged, resumeRow: resumeRow))
    }

    private struct OlderRegexBounds {
        let oldestChanged: Int
        let firstChanged: Int
        let resumeRow: Int
    }

    private nonisolated static func isIncomplete(_ status: SweepOutcome.Status) -> Bool {
        if case .incomplete = status { return true }
        return false
    }

    private nonisolated static func mergeOlderRegexWindow(
        older: PendingOlderSearch, in grid: Grid, timeBudget: Duration, growth: Int,
        bounds: OlderRegexBounds
    ) -> SweepOutcome {
        let deadline = SuspendingClock.now + timeBudget
        let fresh = sweep(
            older.state.query, in: grid, caseSensitive: older.state.caseSensitive, regex: true,
            maxMatches: Search.defaultMatchLimit, timeBudget: timeBudget,
            from: nil, downToRow: bounds.firstChanged - 1)
        if isIncomplete(fresh.status), fresh.resumeRow != nil || fresh.matches.count >= Search.defaultMatchLimit {
            return fresh
        }
        let sliceStart = max(bounds.resumeRow, bounds.oldestChanged)
        let immutablePrior = older.matches.compactMap { range -> SelectionRange? in
            let start = range.start.row - growth
            let end = range.end.row - growth
            guard start > sliceStart, end < bounds.firstChanged else { return nil }
            return SelectionRange(
                start: SelectionPoint(row: start, column: range.start.column),
                end: SelectionPoint(row: end, column: range.end.column))
        }
        let roomAfterFresh = max(0, Search.defaultMatchLimit - fresh.matches.count)
        let keptPrior = Array(immutablePrior.suffix(roomAfterFresh))
        let sliceLimit = roomAfterFresh - keptPrior.count
        var combined = fresh
        combined.unsearchedLines += older.unsearchedLines
        guard sliceLimit > 0 else {
            combined.matches = keptPrior + fresh.matches
            combined.status = .incomplete
            combined.resumeRow = nil
            return combined
        }
        let oldest = grid.documentRowRange.lowerBound
        let remainingBudget = max(.zero, SuspendingClock.now.duration(to: deadline))
        let slice: SweepOutcome
        if sliceStart >= oldest && remainingBudget > .zero {
            slice = sweep(
                older.state.query, in: grid, caseSensitive: older.state.caseSensitive, regex: true,
                maxMatches: sliceLimit, timeBudget: remainingBudget, from: sliceStart)
        } else if sliceStart >= oldest {
            slice = SweepOutcome(matches: [], status: .incomplete, resumeRow: sliceStart)
        } else {
            slice = SweepOutcome(matches: [], status: .complete)
        }
        var merged = slice
        merged.matches.append(contentsOf: keptPrior)
        merged.matches.append(contentsOf: fresh.matches)
        merged.unsearchedLines += combined.unsearchedLines
        if merged.unsearchedLines > 0 || isIncomplete(fresh.status) || immutablePrior.count > keptPrior.count
            || merged.matches.count >= Search.defaultMatchLimit
        {
            merged.status = .incomplete
        }
        return merged
    }

    func clearOlderSearch() {
        olderSearch = nil
        barModel.canSearchOlder = false
    }

    func updateCountLabel() {
        guard bar != nil else { return }
        if status == .invalidPattern {
            barModel.countText = L10n.text("search.invalidPattern")
        } else if status == .patternTooSlow {
            barModel.countText = L10n.text("search.patternTooSlow")
        } else if matches.isEmpty {
            if status == .incomplete, field?.stringValue.isEmpty == false {
                barModel.countText = L10n.text("search.notAllLines")
            } else {
                barModel.countText =
                    field?.stringValue.isEmpty == false ? L10n.text("search.noResults") : ""
            }
        } else if let current = currentMatchIndex {
            barModel.countText =
                "\(current + 1)/\(matches.count)"
                + (status == .incomplete ? "+" : "")
        }
    }

    func toggleSearchCase() {
        caseSensitive.toggle()
        if !ConfigurationStore.shared.update({ $0.searchCaseSensitive = self.caseSensitive }) {
            caseSensitive = ConfigurationStore.shared.configuration.searchCaseSensitive
        }
        barModel.caseSensitive = caseSensitive
        currentMatchAnchor = nil
        updateResults(scrollsToMatch: true)
    }

    func toggleSearchRegex() {
        regex.toggle()
        if !ConfigurationStore.shared.update({ $0.searchRegex = self.regex }) {
            regex = ConfigurationStore.shared.configuration.searchRegex
        }
        barModel.regex = regex
        currentMatchAnchor = nil
        updateResults(scrollsToMatch: true)
    }
}
