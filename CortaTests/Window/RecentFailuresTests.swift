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
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct RecentFailuresTests {
    private let a = NSObject()
    private let b = NSObject()

    private func summary(_ statuses: [String], running: Bool = false) -> RecentCommands {
        var terminal = Terminal()
        for status in statuses {
            terminal.feed(Array("\u{1b}]133;A\u{7}private line\r\n\u{1b}]133;C\u{7}\u{1b}]133;D;\(status)\u{7}".utf8))
        }
        if running { terminal.feed(Array("\u{1b}]133;A\u{7}test\r\n\u{1b}]133;C\u{7}".utf8)) }
        return terminal.recentCommands
    }

    private func source(_ session: NSObject, pane: UUID = UUID(), generation: Int = 1) -> RecentFailures.Source {
        .init(pane: pane, generation: generation, session: ObjectIdentifier(session))
    }

    @Test func windowMenuAndPaletteKeepWaitingPanesIndependent() throws {
        let action = TerminalCommand.recentFailures
        #expect(action.defaultShortcut == nil && action.category == .window)
        #expect(action.action == #selector(AppDelegate.recentFailures(_:)))
        #expect(action.paletteRank > TerminalCommand.manageWorkspaces.paletteRank)
        let main = try #require(NSApp.mainMenu)
        let window = try #require(main.items.first { $0.submenu === NSApp.windowsMenu }?.submenu)
        #expect(window.items.contains { $0.action == action.action })
        #expect(TerminalCommand.nextWaitingPane.defaultShortcut == Shortcut("j", [.command, .option]))
        let ordered = [AgentDirectory.Entry(id: UUID(), title: "Waiting"),
                       AgentDirectory.Entry(id: UUID(), title: "Waiting")]
        let model = CommandPaletteModel(agents: { ordered })
        #expect(model.rows.filter { if case .agent = $0 { return true }; return false } == ordered.map { .agent($0) })
        #expect(model.rows.filter { $0.command == .recentFailures }.count == 1)
        #expect(model.selectedCommand != .recentFailures)
        model.query = action.title
        #expect(model.selectedCommand == .recentFailures)
    }

    @Test func readsOnlyReportedMetadataAndLabelsUnknownOutcomes() {
        var view = RecentFailures()
        let dev = source(a), search = source(b)
        view.include(summary(["1", "0", "130", ""], running: true), source: dev, breadcrumb: "Dev › Build › 1")
        view.include(summary(["2"]), source: search, breadcrumb: "Search › Build › 1")
        view.include(Terminal().recentCommands, source: source(a), breadcrumb: "Build › 1")
        #expect(view.failed == 2 && view.interrupted == 1 && view.succeeded == 1)
        #expect(view.running == 1 && view.unknown == 1)
        #expect(view.unavailable == 1 && view.panes == 3)
        #expect(view.rows.map(\.id.source) == [search, dev])
        #expect(view.rows.map(\.id.failure.status) == [2, 1])
        #expect(view.rows.allSatisfy { !$0.label.contains("private line") })
        #expect(view.coverage.contains(L10n.format("failure.withoutHistory", 1)))
        #expect(!view.counts.isEmpty && !view.counts.contains("%"))
    }

    @Test func zeroResultsNeverClaimSuccess() {
        var view = RecentFailures()
        view.include(summary(["130", ""]), source: source(a), breadcrumb: "Build › 1")
        view.include(Terminal().recentCommands, source: source(b), breadcrumb: "Build › 1")
        let choice = FailureSelection()
        choice.refresh(view)
        choice.move(1)
        #expect(choice.current == nil && choice.selected == nil)
        #expect(view.rows.isEmpty && view.failed == 0 && view.succeeded == 0)
        #expect(view.unavailable == 1 && view.interrupted == 1 && view.unknown == 1)
        #expect(view.emptyTitle == L10n.text("failure.empty"))
        #expect(view.emptyMessage.contains(L10n.format("failure.withoutHistory", 1)))

        let noPanes = RecentFailures()
        #expect(noPanes.emptyTitle == L10n.text("failure.noPanes"))
        #expect(noPanes.emptyMessage == L10n.text("failure.noPanesDetail"))

        var noHistory = RecentFailures()
        noHistory.include(Terminal().recentCommands, source: source(a), breadcrumb: "Build › 1")
        #expect(noHistory.emptyTitle == L10n.text("commandHistory.empty"))
        #expect(noHistory.emptyMessage == L10n.text("failure.explanation"))
    }

    @Test func newestHundredAcrossPanesAndUntruncatedCounts() {
        var view = RecentFailures()
        let earlier = summary(Array(repeating: "1", count: 300))
        let later = summary(Array(repeating: "3", count: 80))
        view.include(later, source: source(b), breadcrumb: "Later")
        view.include(earlier, source: source(a), breadcrumb: "Earlier")
        #expect(view.rows.count == 100 && view.failed == 380)
        #expect(view.rows.prefix(80).allSatisfy { $0.breadcrumb == "Later" })
        #expect(view.rows.last?.id.failure.id == 280)
        #expect(view.coverage.contains(L10n.format("failure.shown", 100)))
    }

    @Test func refreshFollowsTheSameCommandAfterReorderingThenDropsItsSelection() throws {
        let record = summary(["1"])
        let dev = source(a), search = source(b)
        var original = RecentFailures()
        original.include(record, source: dev, breadcrumb: "Build › Pane 1")
        original.include(record, source: search, breadcrumb: "Build › Pane 1")
        let choice = FailureSelection()
        choice.refresh(original)
        #expect(choice.refreshMessage == original.counts)
        #expect(!choice.move(-1))
        let old = try #require(choice.selected)
        #expect(old.source == dev)
        #expect(choice.move(1))
        #expect(!choice.move(1))
        #expect(choice.selected?.source == search)
        choice.move(-1)
        var moved = RecentFailures()
        moved.include(record, source: search, breadcrumb: "Build › Pane 1")
        moved.include(record, source: dev, breadcrumb: "Docs › Pane 2")
        choice.refresh(moved)
        #expect(choice.selected == old)
        #expect(choice.current?.breadcrumb == "Docs › Pane 2")
        var closed = RecentFailures()
        closed.include(record, source: search, breadcrumb: "Build › Pane 1")
        choice.refresh(closed)
        #expect(choice.refreshMessage == L10n.text("failure.expired"))
        #expect(choice.current == nil && choice.notice == L10n.text("failure.expired"))
        #expect(RecentFailures.jump(to: old, in: []) == .expired)
        #expect(choice.move(1))
        #expect(!choice.move(1))
        #expect(choice.selected?.source == search)
    }

    @Test func replacedSessionOrGenerationNeverReusesAHighlight() throws {
        let record = summary(["1"])
        let dev = source(a)
        var first = RecentFailures()
        first.include(record, source: dev, breadcrumb: "Same")
        for replacement in [source(a, pane: dev.pane, generation: 2), source(b, pane: dev.pane)] {
            let selection = FailureSelection()
            selection.refresh(first)
            let old = try #require(selection.selected)
            var newer = RecentFailures()
            newer.include(record, source: replacement, breadcrumb: "Same")
            selection.refresh(newer)
            #expect(newer.rows.first?.id.failure == old.failure)
            #expect(selection.selected == nil && selection.current == nil)
        }
    }

    @Test func expiredAndBusyNoticesAreDistinct() {
        var first = RecentFailures()
        first.include(summary(["2"]), source: source(a), breadcrumb: "Build")
        let selection = FailureSelection()
        selection.refresh(first)
        selection.report(.busy)
        #expect(selection.current != nil && selection.notice == L10n.text("failure.busy"))
        selection.report(.alternate)
        #expect(selection.current != nil && selection.notice == L10n.text("failure.alternate"))
        selection.report(.expired)
        #expect(selection.current == nil && selection.notice == L10n.text("failure.expired"))
    }

    @Test func aMissingExitStaysUnknownInSinglePaneHistory() {
        var terminal = Terminal()
        terminal.feed(Array("\u{1b}]133;A\u{7}run\r\n\u{1b}]133;D\u{7}".utf8))
        let history = CommandHistoryModel()
        history.refresh(records: terminal.commandRecords.records, grid: terminal.grid, directory: nil)
        #expect(history.rows.first?.statusDescription == L10n.text("failure.unknownExit"))
        history.exitFilter = .succeeded
        #expect(history.rows.isEmpty)
        history.exitFilter = .failed
        #expect(history.rows.isEmpty)
    }

    @Test func interruptedCommandsStayOutOfTheFailedHistoryFilter() {
        var terminal = Terminal()
        terminal.feed(Array("\u{1b}]133;A\u{7}run\r\n\u{1b}]133;D;130\u{7}".utf8))
        let history = CommandHistoryModel()
        history.refresh(records: terminal.commandRecords.records, grid: terminal.grid, directory: nil)
        #expect(history.rows.first?.statusDescription == L10n.text("commandHistory.statusInterrupted"))
        history.exitFilter = .failed
        #expect(history.rows.isEmpty)
        #expect(terminal.commandRecords.last?.didFail == false)
    }
}
