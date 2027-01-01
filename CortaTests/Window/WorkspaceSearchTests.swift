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
import Synchronization
import Testing

@testable import Corta
@testable import CortaTerminal

@MainActor
final class TestWorkspaceSearchScope: WorkspaceSearchScope {
    let panes: [SearchTestHost]
    var active = true
    var generation = 1
    var opened: UUID?
    private let ids: [UUID]
    private let clock = Mutex(SuspendingClock.now)
    var timePerVisit: Duration = .zero

    init(_ hosts: SearchTestHost...) {
        panes = hosts
        ids = hosts.map { _ in UUID() }
    }

    var sources: [WorkspaceSearch.Source]? {
        guard active else { return nil }
        return zip(ids, panes).map { id, host in
            WorkspaceSearch.Source(tab: "Build", pane: id, session: host.searchSessionID, generation: generation)
        }
    }

    func snapshot(_ source: WorkspaceSearch.Source) -> Grid? {
        guard let index = sources?.firstIndex(of: source) else { return nil }
        return panes[index].snapshot()
    }

    func makeSearch() -> WorkspaceSearch {
        WorkspaceSearch(scope: self, now: { self.clock.withLock { $0 } })
    }

    func breadcrumb(_ source: WorkspaceSearch.Source) -> String {
        // The scan has returned. Model time spent before the next pane gets a turn.
        clock.withLock { $0 += timePerVisit }
        return "Dev › Build › 1"
    }

    func reveal(_ row: WorkspaceSearch.Row, query: String) -> Bool {
        guard let grid = snapshot(row.source), row.hit.resolve(query, in: grid) != nil else { return false }
        opened = row.source.pane
        return true
    }
}

@MainActor
@Suite(.serialized)
struct WorkspaceSearchTests {
    @Test func commandIsExplicitAndDoesNotReplaceWaitingPaneShortcut() throws {
        let command = TerminalCommand.findInWorkspace
        #expect(command.defaultShortcut == nil && command.category == .window)
        #expect(command.action == #selector(AppDelegate.findInWorkspace(_:)))
        #expect(command.paletteRank > TerminalCommand.recentFailures.paletteRank)
        #expect(TerminalCommand.nextWaitingPane.defaultShortcut == Shortcut("j", [.command, .option]))
        let window = try #require(NSApp.windowsMenu)
        #expect(window.items.contains { $0.action == command.action })
        let model = CommandPaletteModel(agents: { [] })
        #expect(model.rows.filter { $0.command == .findInWorkspace }.count == 1)
        model.query = command.title
        #expect(model.selectedCommand == .findInWorkspace)
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        #expect(delegate.workspaceAvailability(command.action, in: nil) == false)
        let ordinary = TerminalWindowController(setup: .init())
        ordinary.showWindow(nil)
        ordinary.window?.makeKey()
        #expect(LiveWorkspaceSearch(ordinary) != nil)
        #expect(delegate.workspaceAvailability(command.action, in: ordinary.window) == true)
        ordinary.window?.close()
        for tab in ordinary.tabs { tab.split.teardown() }
    }

    @Test func invalidQueryOrUnavailableSessionDoesNotReadASnapshot() async {
        let host = SearchTestHost()
        let search = WorkspaceSearch(scope: TestWorkspaceSearchScope(host))
        search.query = String(repeating: "错", count: 200)
        search.start()
        #expect(!search.canSearch && search.task == nil)
        host.searchSessionID = nil
        search.query = "error"
        search.start()
        await search.task?.value
        #expect(host.snapshots == 0 && search.rows.isEmpty)
        #expect(search.status.contains(L10n.format("workspaceFind.unavailable", 1)))
    }

    @Test func queryLimitCountsUTF8BytesBeforeRequestingSnapshots() async {
        let host = SearchTestHost()
        let search = TestWorkspaceSearchScope(host).makeSearch()
        search.query = String(repeating: "界", count: 170) + "ab"
        #expect(search.canSearch)
        search.start()
        await search.task?.value
        #expect(host.snapshots == 1)
        search.query += "c"
        search.start()
        #expect(!search.canSearch && search.status == L10n.text("workspaceFind.tooLong"))
        #expect(host.snapshots == 1 && search.task == nil)
    }

    @Test func pageBoundaryReplacesSelectionAndKeepsLongLineWarning() async throws {
        let host = SearchTestHost()
        host.print((1...101).map { "hit \($0)\n" }.joined())
        host.print(String(repeating: "x", count: 17_000) + "hit\n")
        let search = TestWorkspaceSearchScope(host).makeSearch()
        search.query = "hit"
        search.start()
        await search.task?.value
        try #require(search.rows.count == 100 && search.hasOlder)
        let previous = try #require(search.current)
        let firstPage = Set(search.rows.map { $0.hit.rowNumber })
        #expect(firstPage.count == 100 && search.skippedLongLines)
        search.nextPage()
        #expect(search.current == nil)
        await search.task?.value
        #expect(search.rows.map { $0.hit.excerpt } == ["hit 1"])
        #expect(search.rows.allSatisfy { !firstPage.contains($0.hit.rowNumber) })
        #expect(!search.reveal(previous.id) && search.skippedLongLines)
        search.metadata = "other"
        #expect(search.rows.isEmpty && search.current == nil && !search.skippedLongLines)
    }

    @Test func alternateScreenStaysPendingUntilTheShellReturns() async {
        let host = SearchTestHost()
        host.print("error\u{1b}[?1049herror")
        let search = TestWorkspaceSearchScope(host).makeSearch()
        search.query = "error"
        search.start()
        await search.task?.value
        #expect(search.rows.isEmpty && search.hasOlder)
        #expect(search.status.contains(L10n.format("workspaceFind.unavailable", 1)))

        host.print("\u{1b}[?1049l")
        search.nextPage()
        await search.task?.value
        #expect(search.rows.count == 1)
        #expect(!search.status.contains(L10n.format("workspaceFind.unavailable", 1)))
    }

    @Test(arguments: [false, true])
    func oneBusyPaneCannotStarveAnotherOrGrowThePage(sliceExpires: Bool) async throws {
        let noisy = SearchTestHost()
        noisy.print(String(repeating: "error\n", count: 180))
        let quiet = SearchTestHost()
        quiet.print("single error")
        let scope = TestWorkspaceSearchScope(noisy, quiet)
        if sliceExpires { scope.timePerVisit = Search.regexTimeBudget }
        let search = scope.makeSearch()
        search.query = "error"
        search.start()
        await search.task?.value
        #expect(search.hasOlder)
        #expect(search.rows.count == Search.pageMatchLimit / 2 + (sliceExpires ? 0 : 1))
        if sliceExpires {
            #expect(quiet.snapshots == 0)
        } else {
            #expect(search.rows.last?.hit.excerpt == "single error")
        }
        let old = try #require(search.rows.first?.id)
        var hits = search.rows.count
        for page in 0..<8 where search.hasOlder {
            search.nextPage()
            await search.task?.value
            if sliceExpires && page == 0 {
                #expect(search.rows.first?.hit.excerpt == "single error")
            }
            #expect(search.rows.count <= Search.pageMatchLimit)
            hits += search.rows.count
            #expect(!search.reveal(old))
        }
        #expect(!search.hasOlder && hits == 181)
        #expect(scope.opened == nil)
    }

    @Test func sessionReuseAndDocumentRewriteCannotRedirectASelection() async throws {
        let pane = SearchTestHost()
        pane.print("error old")
        let scope = TestWorkspaceSearchScope(pane)
        let search = WorkspaceSearch(scope: scope)
        search.query = "error"
        search.start()
        await search.task?.value
        let first = try #require(search.current?.id)
        scope.generation += 1
        #expect(!search.reveal(first))
        #expect(search.rows.isEmpty && search.status == L10n.text("workspaceFind.expired"))
        search.start()
        await search.task?.value
        let replacement = try #require(search.current?.id)
        pane.print("\rerror new")
        #expect(!search.reveal(replacement))
        #expect(scope.opened == nil)
    }

    @Test func zeroResultStatesDistinguishTrueZeroPartialAndFilteredOut() async throws {
        let host = SearchTestHost()
        host.print("alpha beta\n")
        let scope = TestWorkspaceSearchScope(host)
        let search = scope.makeSearch()
        search.query = "missing"
        search.start()
        await search.task?.value
        #expect(search.zeroResultState == .noMatches)

        // Filtered out by output mode preserves query on reset.
        search.output = .failed
        search.start()
        await search.task?.value
        #expect(search.zeroResultState == .filteredOut(metadataExcluded: 0, outputFilter: .failed))
        search.clearFiltersAndSearch()
        await search.task?.value
        #expect(search.query == "missing" && search.output == .all)

        // Unavailable session reports partialSources.
        host.searchSessionID = nil
        search.start()
        await search.task?.value
        #expect(search.zeroResultState == .partialSources(unavailable: 1, alternate: 0, skippedLongLines: false))

        // Alternate screen keeps pagination pending (hasOlder).
        host.searchSessionID = UUID()
        host.print("\u{1b}[?1049hmissing")
        search.start()
        await search.task?.value
        #expect(search.zeroResultState == .hasOlder)
    }

    @Test func mixedNormalAlternateAndUnavailablePanesStayIsolatedAcrossPages() async throws {
        let normal = SearchTestHost()
        normal.print("alpha match\n")
        let alternate = SearchTestHost()
        alternate.print("beta match\u{1b}[?1049hhidden")
        let unready = SearchTestHost()
        unready.print("gamma match\n")
        unready.searchSessionID = nil

        let scope = TestWorkspaceSearchScope(normal, alternate, unready)
        let search = scope.makeSearch()
        search.query = "match"
        search.start()
        await search.task?.value
        #expect(search.rows.map(\.hit.excerpt) == ["alpha match"])
        #expect(search.unavailableCount == 1 && search.skippedAlternateCount == 1)
        #expect(search.hasOlder && unready.snapshots == 0)
        #expect(search.status.contains(L10n.format("workspaceFind.unavailable", 2)))

        alternate.print("\u{1b}[?1049l")
        search.nextPage()
        await search.task?.value
        #expect(search.rows.map(\.hit.excerpt) == ["beta match"])
        #expect(search.skippedAlternateCount == 0 && search.unavailableCount == 1)
        #expect(!search.hasOlder && unready.snapshots == 0)
    }
}

extension PaneSearchTests {
    @Test func workspaceSearchReadsOnlyRequestedPanesAndRevealsTheChosenIdentity() async throws {
        let left = SearchTestHost()
        let right = SearchTestHost()
        let outside = SearchTestHost()
        for host in [left, right, outside] { host.print("identical error\n") }
        let scope = TestWorkspaceSearchScope(left, right)
        let search = scope.makeSearch()
        search.query = "ERROR"
        #expect(left.snapshots == 0 && right.snapshots == 0)
        search.start()
        await search.task?.value
        #expect(left.snapshots == 1 && right.snapshots == 1)
        #expect(search.rows.count == 2 && !search.hasOlder)
        #expect(!search.move(-1))
        #expect(search.move(1))
        #expect(!search.move(1))
        let row = try #require(search.current)
        #expect(search.reveal(row.id))
        #expect(scope.opened == scope.sources?.last?.pane)
        #expect(outside.snapshots == 0)
        #expect(left.search.bar == nil && right.search.bar == nil)
    }

    @Test(arguments: ["cancel", "edit", "session", "workspace", "replace"])
    func workspaceSearchRejectsLatePages(_ change: String) async throws {
        let host = SearchTestHost()
        host.print("error")
        let scope = TestWorkspaceSearchScope(host)
        let search = WorkspaceSearch(scope: scope)
        let entered = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        search.scanGate = {
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 10)
        }
        search.query = "error"
        search.start()
        let first = try #require(search.task)
        try #require(await waitUpTo(5) { entered.withLock { $0 } })
        switch change {
        case "cancel": search.reset()
        case "edit": search.query = "new text"
        case "session": host.searchSessionID = UUID()
        case "workspace": scope.active = false
        default:
            search.scanGate = nil
            search.query = "absent"
            search.start()
            await Task.yield()
            #expect(host.snapshots == 1)
        }
        release.signal()
        await first.value
        await search.task?.value
        #expect(search.rows.isEmpty && !search.running && !search.hasOlder)
        #expect(scope.opened == nil)
        if change == "session" || change == "workspace" {
            #expect(search.status == L10n.text("workspaceFind.expired"))
        }
        if change == "replace" { #expect(host.snapshots == 2) }
    }
}
