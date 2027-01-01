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

import Foundation
import Testing
@testable import Corta

extension RemoteEditStoreTests {
    @Test("Refresh recovers a repaired manifest after an unreadable first load without restarting")
    func repairedManifestAfterInitialFailure() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = RemoteEditStore(rootURL: root)
        let copy = try stage(original, "recover")
        await original.finishManifestWrites()
        let url = original.manifestURL
        let good = try Data(contentsOf: url)
        try Data("{".utf8).write(to: url)
        let store = RemoteEditStore(rootURL: root)
        #expect(await store.inventory() == nil)
        try FileManager.default.removeItem(at: url)
        #expect(await store.inventory() == nil)
        #expect(store.manifestReadError != nil)
        try good.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(await store.inventory()?.count == 1)
        #expect(store.manifestReadError == nil)
        #expect(store.copies[copy.id] == copy)
        #expect(try Data(contentsOf: url) == good)
        #expect(try Data(contentsOf: store.localURL(for: copy)) == Data("base".utf8))
    }

    @Test("Unsupported and ambiguous manifests stay unavailable until replaced with a valid one")
    func rejectedManifestRecovery() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = RemoteEditStore(rootURL: root)
        let copy = try stage(original, "app/keep")
        await original.finishManifestWrites()
        let url = original.manifestURL
        let good = try Data(contentsOf: url)
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "box"), directory: "/app", usesAlias: false)
        var invalid = copy
        invalid.remotePath = "/app/second"
        invalid.localFile = "../outside"
        let samples = [
            RemoteEditStore.Persisted(version: 999, copies: []),
            RemoteEditStore.Persisted(version: 1, copies: [copy, copy]),
            RemoteEditStore.Persisted(version: 1, copies: [copy, invalid]),
        ]
        for sample in samples {
            let bytes = try JSONEncoder().encode(sample)
            try bytes.write(to: url)
            let store = RemoteEditStore(rootURL: root)
            #expect(store.copies.isEmpty)
            #expect(await store.inventory() == nil)
            #expect(await RemoteEditStore.reviewOffline(project, rootURL: root) == nil)
            #expect(try Data(contentsOf: url) == bytes)
            try good.write(to: url)
            let stamp = CopyStamp(url)
            #expect(await store.inventory()?.count == 1)
            #expect(await RemoteEditStore.reviewOffline(project, rootURL: root)?.first?.id == copy.id)
            #expect(CopyStamp(url) == stamp)
            #expect(try Data(contentsOf: url) == good)
            #expect(try Data(contentsOf: store.localURL(for: copy)) == Data("base".utf8))
        }
    }

    @Test("project review does not clean or rewrite a matching copy")
    func projectReviewLeavesCleanupAlone() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        await store.finishMaintenance()
        let copy = try stage(store, "app/main.rs")
        await store.finishManifestWrites()
        let before = try Data(contentsOf: store.manifestURL)
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "box"),
            directory: "/app", usesAlias: false)
        let reviewed = try #require(await store.reviewProject(project))
        #expect(reviewed.map(\.id) == [copy.id])
        #expect(reviewed.first?.content == .unchanged)
        #expect(try Data(contentsOf: store.manifestURL) == before)
        #expect(try Data(contentsOf: store.localURL(for: copy)) == Data("base".utf8))
        #expect(await store.inventory()?.count == 1)
    }

    private func stage(
        _ store: RemoteEditStore, _ name: String, known: Bool = true
    ) throws -> RemoteEditStore.RemoteCopy {
        let bytes = Data("base".utf8)
        let copy = store.recordDownload(
            host: "box", remotePath: "/" + name, remoteSize: 4, remoteMTime: 1,
            remoteDigest: known ? RemoteEditStore.sha256Hex(bytes) : nil)
        let url = store.localURL(for: copy)
        try store.secureCopy(at: url)
        try bytes.write(to: url)
        return copy
    }

    @Test("Only unchanged copies leave, including on a second cleanup and after relaunch")
    func localCleanup() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let safe = try stage(store, "safe")
        let changed = try stage(store, "edited")
        let ignored = try stage(store, "ignored")
        let unknown = try stage(store, "unknown", known: false)
        let edit = Data("edit".utf8)
        for copy in [changed, ignored] { try edit.write(to: store.localURL(for: copy)) }
        store.recordApproved(ignored, digest: RemoteEditStore.sha256Hex(edit))
        let preview = try #require(await store.inventory())
        #expect(preview.count == 4 && preview.pending == 3 && preview.bytes == 16)
        #expect(preview.eligible.map(\.copy.id) == [safe.id])
        #expect(preview.estimated == 4)
        let result = await store.clean(preview)
        #expect(result.count == 1 && result.bytes == 4 && result.skipped == 0)
        #expect(await store.clean(preview).count == 0)
        #expect(!FileManager.default.fileExists(atPath: store.localURL(for: safe).path))
        await store.pruneStaleCopies(now: .distantFuture)
        let reloaded = RemoteEditStore(rootURL: root)
        #expect(Set(reloaded.copies.keys) == [changed.id, ignored.id, unknown.id])
        #expect(try Data(contentsOf: store.localURL(for: ignored)) == edit)
    }

    @Test("An editor descriptor, a link and a replacement inode invalidate cleanup")
    func externalUseAndLinks() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let editor = store.localURL(for: try stage(store, "editor"))
        let link = store.localURL(for: try stage(store, "link"))
        let replacement = store.localURL(for: try stage(store, "replacement"))
        let preview = try #require(await store.inventory())
        #expect(preview.eligible.count == 3)
        let handle = try FileHandle(forReadingFrom: editor)
        defer { try? handle.close() }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: editor)
        try Data("base".utf8).write(to: replacement, options: .atomic)
        let result = await store.clean(preview)
        #expect(result.count == 0 && result.skipped == 3)
        let next = try #require(await store.inventory())
        #expect(next.bytes == nil && next.eligible.count == 1)
        #expect(next.eligible.first?.copy.remotePath == "/replacement")
        #expect(try Data(contentsOf: link) == Data("base".utf8))
    }

    @Test("A failed retirement restores its manifest entry while another removal succeeds")
    func partialFailure() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let kept = try stage(store, "kept")
        _ = try stage(store, "gone")
        let preview = try #require(await store.inventory())
        let parent = store.localURL(for: kept).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { chmod(parent.path, 0o700) }
        let result = await store.clean(preview)
        #expect(result.count == 1 && result.skipped == 1 && result.bytes == 4)
        #expect(store.copies == [kept.id: kept])
        #expect(RemoteEditStore(rootURL: root).copies == store.copies)
        #expect(try Data(contentsOf: store.localURL(for: kept)) == Data("base".utf8))
    }

    @Test("Read-only, unreadable and newer manifests stop an already previewed cleanup")
    func manifestProtection() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let copy = try stage(store, "kept")
        let preview = try #require(await store.inventory())
        let file = root.appendingPathComponent("manifest.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        #expect(await store.clean(preview).skipped == 1)
        #expect(await RemoteEditStore(rootURL: root).inventory() == nil)
        for text in ["invalid", #"{"version":999,"copies":[]}"#] {
            try Data(text.utf8).write(to: file, options: .atomic)
            #expect(await store.clean(preview).skipped == 1)
            #expect(await RemoteEditStore(rootURL: root).inventory() == nil)
            #expect(try Data(contentsOf: file) == Data(text.utf8))
        }
        #expect(store.copies[copy.id] != nil)
        #expect(try Data(contentsOf: store.localURL(for: copy)) == Data("base".utf8))
    }
}

extension RemoteEditCoordinatorTests {
    @Test("Conflicts, checks and uploads protect an unchanged file, and reopening invalidates a running scan")
    func activeCopies() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let coordinator = fixture.coordinator
        let store = fixture.store
        let copy = try await coordinator.materialize(host: "build-box", remotePath: "/srv/app/main.rs")
        let preview = try #require(await store.inventory())
        #expect(preview.eligible.count == 1)
        coordinator.pendingConflicts = [.init(
            copy: copy, remoteDescription: "new", atDownloadDescription: "old", remoteDeleted: false)]
        #expect(await store.inventory()?.pending == 1)
        #expect(await store.clean(preview).skipped == 1)
        coordinator.pendingConflicts = []
        coordinator.pendingChecks[copy.id] = DispatchWorkItem {}
        #expect(await store.clean(preview).skipped == 1)
        coordinator.pendingChecks[copy.id] = nil
        coordinator.uploadsInFlight.insert(copy.id)
        #expect(await store.clean(preview).skipped == 1)
        coordinator.uploadsInFlight.remove(copy.id)
        let stale = await store.inventory {
            _ = try? await coordinator.open(host: copy.host, remotePath: copy.remotePath, line: 1, column: nil)
        }
        #expect(stale == nil)
        #expect(coordinator.watches[copy.id] != nil)
        coordinator.unwatch(copy.id)
        #expect(await store.inventory()?.eligible.isEmpty == true)
        #expect(await store.clean(preview).skipped == 1)
        #expect(fixture.fake.transferCalls.count == 1)
        #expect(try Data(contentsOf: fixture.localCopyURL) == Data("remote v1".utf8))
    }
}

extension RemoteEditStoreTests {
    @Test("Restore of mtime, hard links and a linked parent cannot authorize removal")
    func replacedAfterPreview() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let edit = store.localURL(for: try stage(store, "edit"))
        let linked = store.localURL(for: try stage(store, "linked"))
        let nested = store.localURL(for: try stage(store, "nested"))
        let preview = try #require(await store.inventory())
        #expect(preview.eligible.count == 3)
        let manager = FileManager.default
        let previous = try manager.attributesOfItem(atPath: edit.path)
        try Data("work".utf8).write(to: edit)
        let modified = try #require(previous[.modificationDate] as? Date)
        try manager.setAttributes([.modificationDate: modified], ofItemAtPath: edit.path)
        try manager.linkItem(at: linked, to: root.appendingPathComponent("other"))
        let parent = nested.deletingLastPathComponent()
        let moved = root.appendingPathComponent("moved")
        try manager.moveItem(at: parent, to: moved)
        try manager.createSymbolicLink(at: parent, withDestinationURL: moved)
        #expect(await store.clean(preview).skipped == 3)
        #expect(await store.inventory()?.eligible.isEmpty == true)
        #expect(try Data(contentsOf: edit) == Data("work".utf8))
        #expect(try Data(contentsOf: linked) == Data("base".utf8))
        #expect(try Data(contentsOf: nested) == Data("base".utf8))
        #expect(store.copies.count == 3)
    }
}
