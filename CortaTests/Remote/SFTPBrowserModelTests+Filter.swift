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

import CortaSFTP
import Foundation
import Testing
@testable import Corta

extension SFTPBrowserModelTests {
    @Test("Private browsing permits deliberate downloads but never requests a managed editor copy")
    func privateFileSelection() async {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("selected.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        await model.entryPreparation?.value
        model.selection = ["selected.txt"]
        #expect(model.canEditSelection)
        model.isPrivate = true
        model.onEditFile = { _ in Issue.record("A private browser requested a persistent copy.") }
        #expect(!model.canEditSelection)
        #expect(model.canDownloadSelection)
        model.requestEdit()
    }

    @Test("filename filtering spans pages and restores the previous page without listing again")
    func filterAcrossPages() async throws {
        let fake = FakeSFTPClient()
        let size = SFTPBrowserModel.listingPageSize
        fake.listings["/srv/app"] = (0...size).map { makeEntry("item-\($0)", size: UInt64($0)) }
            + [makeEntry(".item-2000")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.selection = ["item-0"]
        model.filterDirectory("ITEM-2000")
        #expect(!model.canDownloadSelection)
        #expect(model.visibleEntries(for: ["item-0"]).isEmpty)
        await model.entryPreparation?.value
        #expect(model.listedEntries.map(\.name) == ["item-2000"])
        #expect(model.selection.isEmpty)
        model.showsHiddenFiles = true
        await model.entryPreparation?.value
        #expect(model.entries.count == 2)
        model.selection = [".item-2000"]
        model.showsHiddenFiles = false
        #expect(!model.canEditSelection)
        #expect(model.visibleEntries(for: [".item-2000"]).isEmpty)
        await model.entryPreparation?.value
        #expect(model.selection.isEmpty)
        model.filterDirectory("")
        await model.entryPreparation?.value
        model.showListingPage(1)
        model.filterDirectory("item")
        await model.entryPreparation?.value
        #expect(model.listingPage == 0)
        #expect(model.listingPageCount == 2)
        #expect(model.entries.count == size + 1)
        model.showListingPage(1)
        #expect(model.listedEntries.map(\.name) == ["item-2000"])
        model.filterDirectory("item-1")
        let stale = model.entryPreparation
        model.filterDirectory("item-20")
        model.sortColumn = .size
        model.sortAscending = false
        await model.entryPreparation?.value
        await stale?.value
        #expect(model.listingPage == 0)
        #expect(model.entries.count == 12)
        #expect(model.entries.first?.name == "item-2000")
        model.filterDirectory("absent")
        await model.entryPreparation?.value
        #expect(model.listedEntries.isEmpty)
        model.filterDirectory("")
        await model.entryPreparation?.value
        #expect(model.listingPage == 1)
        #expect(model.listedEntries.map(\.name) == ["item-0"])
        #expect(fake.listingCalls == ["/srv/app"])
    }

    @Test("a same-directory refresh preserves visible selections and clamps a restored page")
    func filterDuringRefresh() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = (0...2_001).map { makeEntry("doc-\($0)") }
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.showListingPage(1)
        model.selection = ["doc-2000", "doc-2001"]
        fake.listings["/srv/app"]?.removeLast()
        model.refresh()
        await model.loadTask?.value
        #expect(model.listingPage == 1)
        #expect(model.selection == ["doc-2000"])
        model.filterDirectory("2000")
        await model.entryPreparation?.value
        #expect(model.selection == ["doc-2000"])
        fake.listings["/srv/app"] = [makeEntry("new match"), makeEntry("new doc")]
        model.refresh()
        model.filterDirectory("match")
        await model.loadTask?.value
        #expect(model.listedEntries.map(\.name) == ["new match"])
        #expect(model.selection.isEmpty)
        model.filterDirectory("")
        await model.entryPreparation?.value
        #expect(model.listingPage == 0)
        #expect(model.entries.count == 2)
        fake.listings["/next"] = [makeEntry("other")]
        model.navigate(to: "/next")
        model.filterDirectory("doc")
        await model.loadTask?.value
        #expect(model.filterText.isEmpty)
        #expect(model.listedEntries.map(\.name) == ["other"])
    }
}
