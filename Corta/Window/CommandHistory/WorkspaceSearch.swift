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
import Observation

/// A search is tied to the window that opened it. A missing list invalidates
/// the operation, whereas an empty list is a workspace with no live terminals.
@MainActor
protocol WorkspaceSearchScope: AnyObject {
    var sources: [WorkspaceSearch.Source]? { get }
    func configure(allWindows: Bool)
    func matches(_ source: WorkspaceSearch.Source, metadata: String) -> Bool
    func capture(_ source: WorkspaceSearch.Source) -> WorkspaceOutput?
    func copy(_ row: WorkspaceSearch.Row, query: String) async -> Bool
    func isAlternateScreenActive(_ source: WorkspaceSearch.Source) -> Bool?
    func snapshot(_ source: WorkspaceSearch.Source) -> Grid?
    func breadcrumb(_ source: WorkspaceSearch.Source) -> String
    func reveal(_ row: WorkspaceSearch.Row, query: String) -> Bool
}

extension WorkspaceSearchScope {
    func configure(allWindows: Bool) {}
    func matches(_ source: WorkspaceSearch.Source, metadata: String) -> Bool { metadata.isEmpty }
    func capture(_ source: WorkspaceSearch.Source) -> WorkspaceOutput? {
        snapshot(source).map { WorkspaceOutput($0) }
    }
    func copy(_ row: WorkspaceSearch.Row, query: String) async -> Bool { false }
    func isAlternateScreenActive(_ source: WorkspaceSearch.Source) -> Bool? { nil }
}

@Observable
final class WorkspaceSearch {
    struct Source: Equatable {
        let tab: String
        let pane: UUID
        let session: UUID?
        let generation: Int
        var window: ObjectIdentifier?
        var workspace: UUID?
    }

    struct Row: Identifiable {
        let id = UUID()
        let source: Source
        let hit: Search.LineHit
        let breadcrumb: String
        let matchRange: Range<String.Index>?
        var command: WorkspaceOutput.Command?
    }

    private struct Visit {
        let source: Source
        var cursor: Search.LineCursor?
    }

    private let scope: any WorkspaceSearchScope
    private let now: @Sendable () -> SuspendingClock.Instant
    private var original: [Source]?
    private var pending: [Visit] = []
    private(set) var totalSources = 0
    private(set) var metadataExcluded = 0
    private var unavailable = 0
    private var skippedAlt = Set<UUID>()
    private var skippedLines = false
    private var searched = false
    private var expired = false
    var unavailableCount: Int { unavailable }
    var skippedAlternateCount: Int { skippedAlt.count }
    var skippedLongLines: Bool { skippedLines }
    var hasSearched: Bool { searched }
    var isExpired: Bool { expired }

    var canClearFilters: Bool {
        output != .all || !metadata.isEmpty
    }
    private(set) var rows: [Row] = []
    private(set) var selected: UUID?
    private(set) var running = false
    var allWindows = false { didSet { if allWindows != oldValue { reset() } } }
    var output = WorkspaceOutput.Filter.all { didSet { if output != oldValue { reset() } } }
    var metadata = "" { didSet { if metadata != oldValue { reset() } } }
    private(set) var copying = false
    private(set) var copyStatus: String?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    var query = "" {
        didSet { if query != oldValue { reset() } }
    }

    /// A replacement search waits for the cancelled worker to release its
    /// snapshot. This includes closing and immediately opening a new panel.
    private static var previous: Task<Void, Never>?
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored var scanGate: (@Sendable () -> Void)?

    init(scope: any WorkspaceSearchScope, now: @escaping @Sendable () -> SuspendingClock.Instant = { .now }) {
        self.scope = scope
        self.now = now
    }

    var current: Row? { rows.first { $0.id == selected } }
    var hasOlder: Bool { !running && !pending.isEmpty }
    var canSearch: Bool {
        !running && !query.isEmpty && query.utf8.count <= Search.pageQueryByteLimit
    }

    var status: String {
        if query.utf8.count > Search.pageQueryByteLimit { return L10n.text("workspaceFind.tooLong") }
        if let copyStatus { return copyStatus }
        if running { return L10n.text("workspaceFind.running") }
        if expired { return L10n.text("workspaceFind.expired") }
        guard searched else { return L10n.text("workspaceFind.hint") }
        var parts = [L10n.format("workspaceFind.matches", rows.count)]
        if hasOlder { parts.append(L10n.text("workspaceFind.partial")) }
        let skipped = unavailable + skippedAlt.count
        if skipped > 0 { parts.append(L10n.format("workspaceFind.unavailable", skipped)) }
        if skippedLines { parts.append(L10n.text("workspaceFind.skipped")) }
        return parts.joined(separator: "  ")
    }

    func start() {
        reset()
        guard canSearch else { return }
        scope.configure(allWindows: allWindows)
        guard let sources = scope.sources else { return invalidate() }
        original = sources
        totalSources = sources.count
        let filtered = sources.filter { metadata.isEmpty || scope.matches($0, metadata: metadata) }
        metadataExcluded = sources.count - filtered.count
        pending = filtered.filter { $0.session != nil }.map { Visit(source: $0) }
        unavailable = filtered.count - pending.count
        nextPage()
    }

    func clearFiltersAndSearch() {
        let savedQuery = query
        output = .all
        metadata = ""
        query = savedQuery
        if canSearch { start() }
    }

    func nextPage() {
        guard canSearch, let original, !searched || !pending.isEmpty else { return }
        guard original == scope.sources else { return invalidate() }
        cancelCopy()
        running = true
        rows.removeAll()
        selected = nil
        let previous = Self.previous
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await self.searchPage()
        }
        self.task = task
        Self.previous = task
    }

    func copy(_ id: UUID) {
        guard !copying, let row = rows.first(where: { $0.id == id }), row.command != nil,
              let original, original == scope.sources else { return }
        copying = true
        copyStatus = nil
        copyTask = Task { [weak self, scope, query] in
            let copied = await scope.copy(row, query: query)
            guard let self, !Task.isCancelled else { return }
            self.copyStatus = L10n.text(copied ? "toast.copiedCommandOutput" : "workspaceFind.copyUnavailable")
            self.copying = false
            self.copyTask = nil
        }
    }

    private func cancelCopy() {
        copyTask?.cancel()
        copyTask = nil
        copying = false
        copyStatus = nil
    }

    func reset() {
        cancelCopy()
        task?.cancel()
        task = nil
        original = nil
        pending.removeAll()
        totalSources = 0
        metadataExcluded = 0
        rows.removeAll()
        selected = nil
        unavailable = 0
        skippedAlt.removeAll()
        running = false
        searched = false
        expired = false
        skippedLines = false
    }

    func checkScope() {
        if let original, scope.sources != original { invalidate() }
    }

    private func invalidate() {
        reset()
        expired = true
    }

    @discardableResult
    func move(_ step: Int) -> Bool {
        guard !rows.isEmpty else { return false }
        let previous = selected
        let index = rows.firstIndex(where: { $0.id == selected }) ?? (step > 0 ? -1 : rows.count)
        selected = rows[min(rows.count - 1, max(0, index + step))].id
        return selected != previous
    }

    func reveal(_ id: UUID) -> Bool {
        guard let row = rows.first(where: { $0.id == id }) else { return false }
        guard let original, original == scope.sources, scope.reveal(row, query: query) else {
            invalidate()
            return false
        }
        return true
    }

    /// If an entire slice has no matches, continue without asking the user
    /// to step through empty pages. A single explicit action gets at most
    /// four slices, even with a continuously growing history.
    private func searchPage() async {
        for index in 0..<4 {
            guard !Task.isCancelled else { return }
            let deadline = now() + Search.regexTimeBudget
            guard let (found, scannedPrimary) = await visitPanes(until: deadline), !Task.isCancelled else { return }
            guard let original, original == scope.sources else { return invalidate() }
            if found.isEmpty, scannedPrimary, !pending.isEmpty, index < 3 { continue }
            rows = found
            if selected == nil { selected = found.first?.id }
            searched = true
            running = false
            task = nil
            return
        }
    }

    /// Share this slice's time and space across panes. Put any unfinished
    /// visits behind the ones that have not had a turn yet.
    private func visitPanes(until deadline: SuspendingClock.Instant) async -> ([Row], Bool)? {
        var found: [Row] = []
        var scannedPrimary = false
        for remaining in stride(from: pending.count, through: 1, by: -1) {
            guard !Task.isCancelled else { return nil }
            guard found.count < Search.pageMatchLimit, now() < deadline else { break }
            guard let original, original == scope.sources else {
                invalidate()
                return nil
            }
            var visit = pending.removeFirst()
            let room = max(1, (Search.pageMatchLimit - found.count) / remaining)
            let now = self.now()
            let slice = min(deadline, now + max(.milliseconds(5), now.duration(to: deadline) / remaining))
            let output = await read(visit, limit: room, deadline: slice)
            guard !Task.isCancelled else { return nil }
            guard original == scope.sources, let output, !output.lines.expired else {
                invalidate()
                return nil
            }
            let page = output.lines
            if page.skippedAlternate {
                skippedAlt.insert(visit.source.pane)
                pending.append(visit)
                continue
            }
            scannedPrimary = true
            skippedAlt.remove(visit.source.pane)
            let location = scope.breadcrumb(visit.source)
            found += page.hits.map { hit in
                Row(source: visit.source, hit: hit, breadcrumb: location,
                    matchRange: Self.matchRange(of: query, in: hit.excerpt), command: output.commands[hit.rowNumber])
            }
            if !page.hits.isEmpty {
                rows = found
                if selected == nil { selected = found.first?.id }
            }
            skippedLines = skippedLines || page.skippedLongLines
            if let cursor = page.older {
                visit.cursor = cursor
                pending.append(visit)
            }
        }
        return (found, scannedPrimary)
    }

    private func read(_ visit: Visit, limit: Int, deadline: SuspendingClock.Instant) async -> WorkspaceOutput.Page? {
        if scope.isAlternateScreenActive(visit.source) == true {
            var skipped = Search.LinePage()
            skipped.skippedAlternate = true
            return .init(lines: skipped)
        }
        guard let document = scope.capture(visit.source) else { return nil }
        // An alternate screen is skipped for this visit. The pane can be
        // searched again after the shell returns to the primary screen.
        guard !document.grid.isAlternateScreenActive else {
            var skipped = Search.LinePage()
            skipped.skippedAlternate = true
            return .init(lines: skipped)
        }
        return await Self.scan((query, output), in: document, from: visit.cursor,
                               budget: (limit, deadline), timing: (now, scanGate))
    }

}

extension WorkspaceSearch {
    enum ZeroResultState: Equatable {
        case none
        case expired
        case hasOlder
        case filteredOut(metadataExcluded: Int, outputFilter: WorkspaceOutput.Filter)
        case partialSources(unavailable: Int, alternate: Int, skippedLongLines: Bool)
        case noMatches
    }

    var zeroResultState: ZeroResultState {
        guard rows.isEmpty, !running else { return .none }
        if isExpired { return .expired }
        if hasOlder { return .hasOlder }
        guard hasSearched else { return .none }
        if metadataExcluded > 0 || output != .all {
            return .filteredOut(metadataExcluded: metadataExcluded, outputFilter: output)
        }
        if unavailableCount > 0 || skippedAlternateCount > 0 || skippedLongLines {
            return .partialSources(
                unavailable: unavailableCount, alternate: skippedAlternateCount, skippedLongLines: skippedLongLines)
        }
        return .noMatches
    }

    /// Find the full query or its longest matching prefix using binary search
    /// on pure `String` slices instead of linear countdown over `AttributedString`.
    static func matchRange(of query: String, in excerpt: String) -> Range<String.Index>? {
        guard !query.isEmpty, !excerpt.isEmpty else { return nil }
        if let full = excerpt.range(of: query, options: [.caseInsensitive, .backwards]) {
            return full
        }
        let maxLength = min(query.count - 1, excerpt.count)
        guard maxLength >= 1 else { return nil }
        var low = 1
        var high = maxLength
        var best: Range<String.Index>?
        while low <= high {
            let mid = (low + high) / 2
            let end = query.index(query.startIndex, offsetBy: mid)
            if let match = excerpt.range(of: query[..<end], options: [.caseInsensitive, .backwards]) {
                best = match
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best
    }

    @concurrent
    private static func scan(
        _ request: (query: String, filter: WorkspaceOutput.Filter), in document: WorkspaceOutput,
        from cursor: Search.LineCursor?,
        budget: (limit: Int, deadline: SuspendingClock.Instant),
        timing: (now: @Sendable () -> SuspendingClock.Instant, gate: (@Sendable () -> Void)?)
    ) async -> WorkspaceOutput.Page {
        timing.gate?()
        return document.scan(request.query, filter: request.filter, cursor: cursor, limit: budget.limit) {
            Task.isCancelled || timing.now() >= budget.deadline
        }
    }
}
