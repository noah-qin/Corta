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
import CortaSFTP
import Foundation
import Testing
@testable import Corta

extension SFTPBrowserModelTests {
    @Test func deleteMenusFollowTheCurrentListingAndRecoverAfterCancel() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a"), makeEntry("b")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        await model.entryPreparation?.value
        let owner = SFTPListingTable.Coordinator(model)
        owner.rows = Array(model.listedEntries)
        let table = SFTPTableView()
        table.owner = owner
        table.dataSource = owner
        table.delegate = owner
        table.allowsMultipleSelection = true
        table.reloadData()
        try #require(table.numberOfRows == 2)
        func deleteItem(_ row: Int) -> NSMenuItem? {
            table.contextMenu(forRow: row)?.items.first { $0.representedObject as? String == "delete" }
        }
        #expect(deleteItem(-1) == nil)
        #expect(!model.canDeleteSelection)
        #expect(deleteItem(0)?.isEnabled == true)
        #expect(model.canDeleteSelection)
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        #expect(model.selectedEntries.count == 2)
        model.isLoading = true
        #expect(deleteItem(1)?.isEnabled == false)
        #expect(!model.canDeleteSelection)
        model.requestDelete(model.selectedEntries)
        #expect(model.deletePreparation == nil)
        model.isLoading = false
        model.isDeleting = true
        #expect(deleteItem(1)?.isEnabled == false)
        #expect(!model.canDeleteSelection)
        model.requestDelete(model.selectedEntries)
        #expect(model.deletePreparation == nil)
        model.isDeleting = false
        #expect(deleteItem(1)?.isEnabled == true)
        let prompt = try await deletePrompt(model, names: ["a", "b"])
        model.cancelDelete(prompt.id)
        #expect(model.deleteConfirmation == nil && model.canDeleteSelection)
        #expect(deleteItem(0)?.isEnabled == true)
        #expect(fake.removed.isEmpty)
        model.filterDirectory("a")
        #expect(!model.canDeleteSelection)
        #expect(deleteItem(0)?.isEnabled == false)
        await model.entryPreparation?.value
        #expect(model.canDeleteSelection)
        model.disconnect()
        #expect(!model.canDeleteSelection)
        #expect(deleteItem(0)?.isEnabled == false)
    }

    @Test("only exact dot entries are excluded from the direct child count",
          arguments: [[], ["."], [".."], [".", ".."]])
    func directChildren(dots: [String]) async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("folder", permissions: 0o040755)]
        fake.listings["/srv/app/folder"] = (dots + [".env"]).map { makeEntry($0) }
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.selection = ["folder"]
        model.requestDelete(model.selectedEntries)
        await waitUntil("count") { model.deleteConfirmation != nil }
        let prompt = try #require(model.deleteConfirmation)
        #expect(prompt.message.contains(L10n.format("sftp.delete.message.directory", 1)))
        #expect(fake.listingCalls == ["/srv/app", "/srv/app/folder"])
    }

    private func deletePrompt(_ model: SFTPBrowserModel, names: Set<String>) async throws
        -> SFTPBrowserModel.DeleteConfirmation
    {
        model.selection = names
        model.requestDelete(model.selectedEntries)
        await model.deletePreparation?.value
        return try #require(model.deleteConfirmation)
    }

    @Test("an empty folder and an unreadable one have distinct prompts and cancel removes neither",
          arguments: [true, false])
    func cancelDelete(denied: Bool) async throws {
        let fake = FakeSFTPClient()
        let folder = makeEntry("folder", permissions: 0o040755)
        fake.listings["/srv/app"] = [folder]
        fake.lstatResults["/srv/app/folder"] = folder.attributes
        if denied { fake.listingErrors["/srv/app/folder"] = .server(SFTPStatus(code: .permissionDenied)) }
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let prompt = try await deletePrompt(model, names: ["folder"])
        #expect(prompt.message.contains(L10n.format("sftp.delete.message.directory", 0)) == !denied)
        #expect(prompt.message.contains(L10n.text("sftp.delete.unknown")) == denied)
        #expect(prompt.message.contains(L10n.text("sftp.delete.emptyOnly")))
        model.cancelDelete(prompt.id)
        model.confirmDelete(prompt.id)
        await waitUntil("idle") { !model.isDeleting }
        #expect(model.deleteConfirmation == nil)
        #expect(fake.removed == [])
        #expect(fake.removedDirectories == [])
    }

    @Test("mixed deletion shows each count and keeps each failed path after the refresh")
    func mixedDeletion() async throws {
        let fake = FakeSFTPClient()
        let rows = [
            makeEntry("full", permissions: 0o040755), makeEntry("locked", permissions: 0o040755),
            makeEntry("a.txt"), makeEntry("b.txt"),
        ]
        fake.listings["/srv/app"] = rows
        for row in rows { fake.lstatResults["/srv/app/" + row.filenameUTF8] = row.attributes }
        fake.listings["/srv/app/full"] = [makeEntry(".env"), makeEntry("sub", permissions: 0o040755)]
        let denied = SFTPError.server(SFTPStatus(code: .permissionDenied))
        fake.listingErrors["/srv/app/locked"] = denied
        fake.removalErrors = ["/srv/app/full": .server(SFTPStatus(code: .failure)), "/srv/app/a.txt": denied]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let prompt = try await deletePrompt(model, names: ["full", "locked", "a.txt", "b.txt"])
        #expect(prompt.message.contains(L10n.format("sftp.delete.message.multiple", 4, "build-box")))
        #expect(prompt.message.contains("/srv/app"))
        #expect(prompt.message.contains("full — " + L10n.format("sftp.delete.message.directory", 2)))
        #expect(prompt.message.contains("locked — " + L10n.text("sftp.delete.unknown")))
        #expect(prompt.message.contains("a.txt") && prompt.message.contains("b.txt"))
        #expect(fake.listingCalls == ["/srv/app", "/srv/app/full", "/srv/app/locked"])
        model.confirmDelete(prompt.id)
        model.confirmDelete(prompt.id)
        await waitUntil("delete and refresh") { !model.isDeleting && !model.isLoading }
        #expect(fake.removed == ["/srv/app/a.txt", "/srv/app/b.txt"])
        #expect(fake.removedDirectories == ["/srv/app/full", "/srv/app/locked"])
        #expect(fake.listingCalls.last == "/srv/app")
        #expect(model.deleteFailures.count == 2)
        #expect(model.deleteFailures.contains { $0.contains("/srv/app/full") })
        #expect(model.deleteFailures.contains { $0.contains("/srv/app/a.txt") })
    }

    @Test("a changed selection, superseded prompt or late count cannot authorize a replacement")
    func supersededDeletion() async throws {
        let fake = FakeSFTPClient()
        let folder = makeEntry("slow", permissions: 0o040755)
        let file = makeEntry("new")
        fake.listings["/srv/app"] = [folder, file]
        fake.lstatResults = ["/srv/app/slow": folder.attributes, "/srv/app/new": file.attributes]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let original = try await deletePrompt(model, names: ["new"])
        model.selection = ["slow"]
        #expect(model.deleteConfirmation == nil)
        let gate = Guarded<CheckedContinuation<Void, Never>?>(wrappedValue: nil)
        fake.beforeListing = { path in
            if path == "/srv/app/slow" { await withCheckedContinuation { gate.wrappedValue = $0 } }
        }
        model.requestDelete(model.selectedEntries)
        let pending = try #require(model.deletePreparation)
        await waitUntil("count in progress") { gate.wrappedValue != nil }
        let latest = try await deletePrompt(model, names: ["new"])
        gate.wrappedValue?.resume()
        await pending.value
        model.confirmDelete(original.id)
        model.cancelDelete(original.id)
        #expect(model.deleteConfirmation?.id == latest.id)
        model.cancelDelete(latest.id)
        await waitUntil("idle") { !model.isDeleting }
        #expect(fake.removed == [])
        #expect(fake.removedDirectories == [])
    }

    @Test("reconnecting to the same host and path invalidates both prompts and late counts",
          arguments: [true, false])
    func reconnectBeforeDelete(counting: Bool) async throws {
        let first = FakeSFTPClient()
        let second = FakeSFTPClient()
        let folder = makeEntry("same", permissions: 0o040755)
        for fake in [first, second] {
            fake.listings["/srv/app"] = [folder]
            fake.lstatResults["/srv/app/same"] = folder.attributes
        }
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/srv/app") { _ in
            first.closed ? second : first
        }
        defer { model.disconnect() }
        model.connect()
        await waitUntil("connected") { model.connectionState == .connected }
        let original = try await deletePrompt(model, names: ["same"])
        let gate = Guarded<CheckedContinuation<Void, Never>?>(wrappedValue: nil)
        if counting {
            first.beforeListing = { _ in await withCheckedContinuation { gate.wrappedValue = $0 } }
            model.requestDelete(model.selectedEntries)
            await waitUntil("listing") { gate.wrappedValue != nil }
        }
        let pending = model.deletePreparation
        model.disconnect()
        model.connect()
        await waitUntil("reconnected") { model.connectionState == .connected }
        gate.wrappedValue?.resume()
        await pending?.value
        #expect(model.currentPath == "/srv/app")
        #expect(model.deleteConfirmation == nil)
        model.confirmDelete(original.id)
        await waitUntil("idle") { !model.isDeleting }
        for fake in [first, second] {
            #expect(fake.removed == [])
            #expect(fake.removedDirectories == [])
        }
    }

    @Test("refresh invalidates even a same-name selection and old rows cannot start another request")
    func deleteAfterRefresh() async throws {
        let fake = FakeSFTPClient()
        let original = makeEntry("same")
        fake.listings["/srv/app"] = [original]
        fake.lstatResults["/srv/app/same"] = original.attributes
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let prompt = try await deletePrompt(model, names: ["same"])
        fake.listings["/srv/app"] = [makeEntry("same", size: 12)]
        model.refresh()
        await waitUntil("new listing") { !model.isLoading }
        #expect(model.deleteConfirmation == nil)
        model.confirmDelete(prompt.id)
        await waitUntil("idle") { !model.isDeleting }
        model.requestDelete(prompt.entries)
        await model.deletePreparation?.value
        #expect(model.deleteConfirmation == nil)
        #expect(fake.removed == [])
        #expect(fake.removedDirectories == [])
    }

    @Test("a replacement at the same path is skipped even without a browser refresh",
          arguments: [makeEntry("old", size: 999), makeEntry("old", permissions: 0o120777)])
    func changedBeforeDeletion(replacement: SFTPEntry) async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("old")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let prompt = try await deletePrompt(model, names: ["old"])
        fake.lstatResults["/srv/app/old"] = replacement.attributes
        model.confirmDelete(prompt.id)
        await waitUntil("revalidation") { !model.isDeleting && !model.isLoading }
        #expect(fake.removed == [])
        #expect(fake.removedDirectories == [])
        #expect(model.deleteFailures == [L10n.format("sftp.delete.changed", "/srv/app/old")])
    }
}
