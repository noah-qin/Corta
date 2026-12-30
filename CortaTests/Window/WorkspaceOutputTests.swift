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
import Foundation
import Testing

@testable import Corta

@MainActor
@Suite("Searching command output")
struct WorkspaceOutputTests {
    private func session() -> Terminal {
        var terminal = Terminal(rows: 12, columns: 30, scrollbackLimit: 300)
        for status in [1, 130, 0] {
            terminal.feed(Array("\u{1B}]133;A\u{7}$ match \(status)\r\n\u{1B}]133;C\u{7}".utf8))
            terminal.feed(Array("match \(status)\r\nmore \(status)\r\n".utf8))
            terminal.feed(Array("\u{1B}]133;D;\(status)\u{7}".utf8))
        }
        terminal.feed(Array("\u{1B}]133;A\u{7}$ ".utf8))
        return terminal
    }

    @Test func failedAndLastSkipPromptsAndInterruptions() async throws {
        let terminal = session()
        let source = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        let all = source.scan("match", filter: .all, cursor: nil, limit: 100) { false }
        #expect(all.lines.hits.count == 6)
        #expect(all.commands.count == 3)
        let failed = source.scan("match", filter: .failed, cursor: nil, limit: 100) { false }
        #expect(failed.lines.hits.map(\.excerpt) == ["match 1"])
        let last = source.scan("match", filter: .last, cursor: nil, limit: 100) { false }
        #expect(last.lines.hits.map(\.excerpt) == ["match 0"])
        let hit = try #require(failed.lines.hits.first)
        let command = try #require(failed.commands[hit.rowNumber])
        #expect(await source.text(command, hit: hit, query: "match") == "match 1\nmore 1")
        #expect(await source.text(command, hit: hit, query: "other") == nil)
    }

    @Test func noMarksOrEvictedTextNeverClaimsACommand() {
        var terminal = session()
        let missing = WorkspaceOutput(terminal.grid)
        #expect(missing.scan("match", filter: .last, cursor: nil, limit: 100) { false }.lines.hits.isEmpty)
        terminal.feed(Array(String(repeating: "match 1\r\n", count: 400).utf8))
        let evicted = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        #expect(evicted.scan("match", filter: .failed, cursor: nil, limit: 100) { false }.lines.hits.isEmpty)
    }

    @Test func missingOutputBoundaryNeverCopiesACommandContinuation() {
        var terminal = session()
        terminal.feed(Array("first line\r\nsecret continuation\r\n\u{1B}]133;D;1\u{7}".utf8))
        let source = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        let all = source.scan("secret", filter: .all, cursor: nil, limit: 100) { false }
        #expect(all.lines.hits.count == 1)
        #expect(all.commands.isEmpty)
        #expect(source.scan("secret", filter: .failed, cursor: nil, limit: 100) { false }.lines.hits.isEmpty)
        #expect(source.scan("match", filter: .last, cursor: nil, limit: 100) { false }.lines.hits.isEmpty)
    }

    @Test func ordinarySearchLabelsDoNotCountOrExposePrivateWindows() throws {
        let first = TerminalWindowController(setup: .init())
        let hidden = TerminalWindowController(setup: .init(isPrivate: true))
        let last = TerminalWindowController(setup: .init())
        let windows = [first, hidden, last]
        defer {
            for controller in windows {
                for tab in controller.tabs { tab.split.teardown() }
                controller.window?.close()
            }
        }
        let left = try #require(first.selectedTab?.split.panes.first)
        let right = try #require(last.selectedTab?.split.panes.first)
        let secret = try #require(hidden.selectedTab?.split.panes.first)
        let base = L10n.format("workspace.tab", 1) + " › " + L10n.format("workspace.pane", 1)
        let labels = [left, right].map { LiveWorkspaceSearch.breadcrumb(for: $0, in: windows) }
        #expect(labels == [1, 2].map { L10n.format("workspace.ordinaryNumber", $0) + " › " + base })
        #expect(LiveWorkspaceSearch.breadcrumb(for: secret, in: windows).isEmpty)
        #expect(LiveWorkspaceSearch.breadcrumb(for: left, in: [first, hidden]) == base)
        #expect(LiveWorkspaceSearch.breadcrumb(for: right, in: [first]) == "")
    }

    @Test func hostPathAndProgramCanBeCombined() {
        let fields = ["api.example.com", "/src/Corta", "zsh", nil]
        #expect(LiveWorkspaceSearch.matches("API zsh corta", values: fields))
        #expect(!LiveWorkspaceSearch.matches("api swift", values: fields))
    }

    @Test func remoteMetadataExpiresAfterReturningToLocalShell() {
        let report = RemoteContext(host: "api", directory: "/srv/private", provenance: .osc7, reportedAt: .now)
        var tracker = PaneRemoteState.ReportTracker()
        func matches(_ query: String, _ state: PaneRemoteState) -> Bool {
            LiveWorkspaceSearch.matches(query, state: state, localDirectory: "/Users/dev", program: "tool")
        }
        let remote = tracker.resolve(remoteContext: report, hasForegroundJob: true, foregroundProcessName: "ssh")
        #expect(matches("api /srv tool", remote))
        #expect(!matches("/Users/dev", remote))
        let local = tracker.resolve(remoteContext: report, hasForegroundJob: false, foregroundProcessName: nil)
        #expect(matches("/Users/dev", local))
        #expect(!matches("api", local))
        #expect(!matches("/srv", local))
        let next = tracker.resolve(remoteContext: report, hasForegroundJob: true, foregroundProcessName: "ssh")
        #expect(!matches("api", next))
        #expect(!matches("/Users/dev", next))
        #expect(matches("tool", .unknown))
        #expect(!matches("/Users/dev", .unknown))
    }

    @Test func connectionMetadataNeverSearchesIdentityFilePaths() {
        let state = PaneRemoteState.connected(target: "alice@api:2222 -i /keys/id", directory: "/srv")
        #expect(LiveWorkspaceSearch.matches("alice api 2222 /srv", state: state, localDirectory: nil, program: nil))
        #expect(!LiveWorkspaceSearch.matches("/keys/id", state: state, localDirectory: nil, program: nil))
    }

    @Test func changingScopeOrOutputFilterCancelsPreviousRows() async {
        let host = SearchTestHost()
        host.print("match\n")
        let scope = TestWorkspaceSearchScope(host)
        let model = scope.makeSearch()
        model.query = "match"
        model.start()
        await model.task?.value
        #expect(model.rows.count == 1)
        model.allWindows = true
        #expect(model.rows.isEmpty)
        model.start()
        await model.task?.value
        #expect(model.rows.count == 1)
        model.output = .last
        #expect(model.rows.isEmpty)
        model.start()
        await model.task?.value
        #expect(model.rows.isEmpty)
        model.output = .all
        model.metadata = "excluded"
        model.start()
        await model.task?.value
        #expect(model.rows.isEmpty)
    }

    @Test func failedOutputPaginationCrossesOneHundredWithOverlongLineAndStaleTextRejection() async throws {
        var terminal = Terminal(rows: 12, columns: 60, scrollbackLimit: 2_000)
        for index in 1...101 {
            terminal.feed(Array("\u{1B}]133;A\u{7}$ cmd \(index)\r\n\u{1B}]133;C\u{7}fail \(index)\r\n".utf8))
            if index == 50 {
                terminal.feed(Array((String(repeating: "x", count: 17_000) + "fail\r\n").utf8))
            }
            terminal.feed(Array("\u{1B}]133;D;1\u{7}".utf8))
        }
        terminal.feed(Array("\u{1B}]133;A\u{7}$ stop\r\n\u{1B}]133;C\u{7}fail 130\r\n\u{1B}]133;D;130\u{7}".utf8))
        terminal.feed(Array("\u{1B}]133;A\u{7}$ ok\r\n\u{1B}]133;C\u{7}fail 0\r\n\u{1B}]133;D;0\u{7}".utf8))

        let source = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        let first = source.scan("fail", filter: .failed, cursor: nil, limit: 100) { false }
        try #require(first.lines.hits.count == 100)
        #expect(first.lines.skippedLongLines)
        let cursor = try #require(first.lines.older)
        let firstRows = Set(first.lines.hits.map(\.rowNumber))

        let second = source.scan("fail", filter: .failed, cursor: cursor, limit: 100) { false }
        #expect(second.lines.hits.map(\.excerpt) == ["fail 1"])
        #expect(second.lines.older == nil)
        #expect(second.lines.hits.allSatisfy { !firstRows.contains($0.rowNumber) })

        let oldestHit = try #require(second.lines.hits.first)
        let oldestCommand = try #require(second.commands[oldestHit.rowNumber])
        #expect(await source.text(oldestCommand, hit: oldestHit, query: "fail") == "fail 1")

        terminal.feed(Array("\u{1B}[?1049h".utf8))
        let alternate = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        #expect(await alternate.text(oldestCommand, hit: oldestHit, query: "fail") == nil)

        terminal.feed(Array("\u{1B}[?1049l".utf8))
        terminal.grid.clearScrollback()
        let cleared = WorkspaceOutput(terminal.grid, records: terminal.commandRecords)
        #expect(await cleared.text(oldestCommand, hit: oldestHit, query: "fail") == nil)
        #expect(cleared.scan("fail", filter: .failed, cursor: cursor, limit: 100) { false }.lines.expired)
    }
}
