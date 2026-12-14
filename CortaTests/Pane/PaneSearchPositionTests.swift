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

extension PaneSearchTests {
    @Test(arguments: [false, true])
    func sameLineSearch(regex: Bool) async throws {
        let host = SearchTestHost()
        let search = host.search
        host.print(regex ? "中文error A error B error C\n" : "error A error B error C\n")
        search.show()
        defer { search.close() }
        search.regex = regex
        try #require(search.field).stringValue = regex ? "err.r" : "error"
        search.updateResults(scrollsToMatch: true)
        try #require(await waitUpTo(5) { search.task == nil })
        #expect(search.barModel.countText == "3/3")
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/3")
        #expect(search.matches[1].start.column == (regex ? 12 : 8))
        for lines in [1, 20] {
            host.print(String(repeating: "log\n", count: lines))
            host.scrollOffset = min(3, host.terminal.grid.scrollback.count)
            let offset = host.scrollOffset
            search.scheduleBackgroundRefresh()
            try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
            #expect(search.barModel.countText == "2/3")
            #expect(host.scrollOffset == offset)
        }
    }

    @Test func resizeAndRewriteKeepTheClosestStartingCell() async throws {
        let host = SearchTestHost()
        let search = host.search
        host.print("error A error B error C")
        search.show()
        defer { search.close() }
        search.regex = false
        try #require(search.field).stringValue = "error"
        search.updateResults(scrollsToMatch: true)
        await search.task?.value
        search.showPreviousMatch()
        try #require(search.barModel.countText == "2/3")

        host.terminal.resize(rows: 10, columns: 42)
        search.invalidateResults(preservingAnchor: true)
        #expect(search.highlights.isEmpty)
        await search.task?.value
        #expect(search.barModel.countText == "2/3")

        host.print("\r\u{1B}[2Kerror     error")
        search.scheduleBackgroundRefresh()
        try #require(await waitUpTo(5) { search.task == nil && search.pacingWake == nil })
        #expect(search.barModel.countText == "2/2")
        #expect(search.currentMatchAnchor?.column == 10)
    }
}
