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
    @Test("An old picker conflict cannot overwrite a dropped file on a new connection to the same path")
    func staleOverwriteAfterReconnect() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("sample.txt")
        let bytes = Data("synthetic upload".utf8)
        try bytes.write(to: source)
        let first = FakeSFTPClient()
        let second = FakeSFTPClient()
        let path = "/srv/app/sample.txt"
        for fake in [first, second] {
            fake.lstatResults[path] = makeEntry("sample.txt").attributes
        }
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/srv/app") { _ in
            first.closed ? second : first
        }
        defer { model.disconnect() }
        model.connect()
        await waitUntil("connected") { model.connectionState == .connected }
        model.pickUploadFiles = { [source] }
        model.requestUpload()
        await waitUntil("picker conflict") { !model.conflictPrompts.isEmpty }
        let old = try #require(model.conflictPrompts.first)
        #expect(old.path == path)

        model.disconnect()
        try #require(first.closed)
        #expect(model.conflictPrompts.isEmpty)
        model.connect()
        await waitUntil("reconnected") { model.connectionState == .connected }
        model.finishReception(.init(urls: [source], directory: nil, failed: false, timedOut: false),
                              into: model.currentPath, generation: model.connectionGeneration)
        await waitUntil("drop conflict") { !model.conflictPrompts.isEmpty }
        let current = try #require(model.conflictPrompts.first)
        #expect(current.path == path)
        model.resolveConflict(old.id, choice: .overwrite)
        // A transfer started by a stale answer would record its call on a later turn.
        for task in model.transferQueue.jobs.values.compactMap(\.task) { await task.value }
        #expect(model.conflictPrompts == [current])
        model.resolveConflict(current.id, choice: .skip)
        model.resolveConflict(current.id, choice: .overwrite)
        #expect(model.transferQueue.jobs.isEmpty)
        #expect(model.transfers.map(\.state) == [.cancelled(partialKept: false), .skipped])
        #expect(first.transferCalls.isEmpty)
        #expect(second.transferCalls.isEmpty)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test("A stale delete row cannot name a canonically equivalent file after refresh")
    func deleteRequiresOriginalNameBytes() async throws {
        let original = "caf\u{00E9}.txt"
        let replacement = "cafe\u{0301}.txt"
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry(original)]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let stale = try #require(model.entries.first)
        let next = makeEntry(replacement)
        fake.listings["/srv/app"] = [next]
        fake.lstatResults["/srv/app/" + replacement] = next.attributes
        model.refresh()
        await model.loadTask?.value
        let current = try #require(model.entries.first)
        #expect(stale == current)
        #expect(!stale.name.utf8.elementsEqual(current.name.utf8))

        model.selection = [current.id]
        model.requestDelete([stale])
        await model.deletePreparation?.value
        #expect(model.deleteConfirmation == nil)
        model.requestDelete(model.selectedEntries)
        await model.deletePreparation?.value
        let prompt = try #require(model.deleteConfirmation)
        model.cancelDelete(prompt.id)
        model.confirmDelete(prompt.id)
        await waitUntil("delete idle") { !model.isDeleting }
        #expect(fake.removed.isEmpty)
        #expect(fake.removedDirectories.isEmpty)
    }
}

extension RemoteEditCoordinatorTests {
    @Test("Dismissing one host's edit leaves the same path on another host awaiting a decision")
    func dismissEditByDestination() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let coordinator = fixture.coordinator
        let path = "/srv/app/main.rs"
        let first = try await coordinator.materialize(host: "build-box", remotePath: path)
        let second = try await coordinator.materialize(host: "other-box", remotePath: path)
        for copy in [first, second] {
            try Data(copy.host.utf8).write(to: fixture.store.localURL(for: copy))
            await coordinator.noteLocalWrite(copyID: copy.id)
        }
        let pending = try #require(coordinator.pendingUploads.first { $0.id == first.id })
        let other = try #require(coordinator.pendingUploads.first { $0.id == second.id })
        coordinator.dismissUpload(pending)
        #expect(coordinator.pendingUploads == [other])
        #expect(try Data(contentsOf: fixture.localCopyURL) == Data(first.host.utf8))

        // A different save needs a fresh decision even while the other host is pending.
        let revision = Data("next edit".utf8)
        try revision.write(to: fixture.localCopyURL)
        await coordinator.noteLocalWrite(copyID: first.id)
        let fresh = try #require(coordinator.pendingUploads.first { $0.id == first.id })
        #expect(fresh.contentDigest == RemoteEditStore.sha256Hex(revision))
        coordinator.dismissUpload(other)
        #expect(coordinator.pendingUploads == [fresh])
        coordinator.dismissUpload(fresh)
        await fixture.store.finishManifestWrites()
        #expect(coordinator.pendingUploads.isEmpty)
        #expect(coordinator.uploadsInFlight.isEmpty)
        #expect(coordinator.approvedSnapshots.isEmpty)
        #expect(fixture.fake.transferCalls.allSatisfy { !$0.isUpload })
        #expect(try Data(contentsOf: fixture.localCopyURL) == revision)
    }
}
