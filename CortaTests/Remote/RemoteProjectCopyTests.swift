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
    private var rootProject: RemoteProject {
        RemoteProject(workspaceID: UUID(), target: SSHTarget(host: "build-box"),
                      directory: "/srv/app", usesAlias: true)
    }

    private func stageProjectCopy(
        _ store: RemoteEditStore, _ path: String, host: String = "build-box", content: String = "base",
        baseline: String? = RemoteEditStore.sha256Hex(Data("base".utf8))
    ) throws -> RemoteEditStore.RemoteCopy {
        let copy = store.recordDownload(
            host: host, remotePath: path, remoteSize: 4, remoteMTime: 1, remoteDigest: baseline)
        let url = store.localURL(for: copy)
        try store.secureCopy(at: url)
        try Data(content.utf8).write(to: url)
        return copy
    }

    @Test func revealOnlyTargetsTheInspectedLocalFile() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root, performMaintenance: false)
        let change = try stageProjectCopy(store, "/srv/app/main.rs", content: "edited")
        let file = try #require(await store.reviewProject(rootProject)?.first?.file)
        let url = store.localURL(for: change)
        #expect(file.verifiedURL == url)
        try Data("new contents".utf8).write(to: url, options: .atomic)
        #expect(file.verifiedURL == nil)
        let refreshed = try #require(await store.reviewProject(rootProject)?.first?.file)
        #expect(refreshed.verifiedURL == url)
        try FileManager.default.removeItem(at: url)
        #expect(refreshed.verifiedURL == nil)
    }

    @Test func projectScopeUsesTheSSHIdentityAndDirectoryBoundary() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let first = try stageProjectCopy(store, "/srv/app/main.rs", content: "changed")
        let second = try stageProjectCopy(store, "/srv/app/docs/README")
        _ = try stageProjectCopy(store, "/srv/app-old/main.rs", content: "sibling")
        _ = try stageProjectCopy(store, "/srv/app/main.rs", host: "other-box", content: "other")
        _ = try stageProjectCopy(store, "/srv/app/main.rs", host: "dev@build-box", content: "user")
        _ = try stageProjectCopy(store, "/srv/app/main.rs", host: "build-box:2322", content: "port")
        let before = try #require(await store.inventory())
        let manifest = try Data(contentsOf: store.manifestURL)
        let copies = try #require(await store.reviewProject(rootProject))
        #expect(copies.map(\.id) == [first.id, second.id])
        #expect(copies.map(\.content) == [.localChanges, .unchanged])
        #expect(copies.map(\.needsReview) == [true, false])
        #expect(before.count == 6 && before.pending == 5)
        let after = try #require(await store.inventory())
        #expect(after.count == before.count && after.pending == before.pending)
        #expect(try Data(contentsOf: store.manifestURL) == manifest)
        #expect(try Data(contentsOf: store.localURL(for: first)) == Data("changed".utf8))
        let slashed = try stageProjectCopy(store, "/srv/app/notes/")
        #expect(await store.reviewProject(rootProject)?.contains { $0.id == slashed.id } == true)
        #expect(await store.reviewProject(rootProject, limit: 2)?.allSatisfy { $0.content == .unverified } == true)
    }

    @Test func dismissedDiffersFromAnUnknownBaselineOrAnOpenCleanCopy() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        let edit = try stageProjectCopy(store, "/srv/app/edited", content: "edited")
        store.recordApproved(edit, digest: RemoteEditStore.sha256Hex(Data("edited".utf8)))
        let missing = try stageProjectCopy(store, "/srv/app/old", baseline: nil)
        let invalid = try stageProjectCopy(store, "/srv/app/truncated", baseline: "abc")
        let open = try stageProjectCopy(store, "/srv/app/open")
        let file = try FileHandle(forReadingFrom: store.localURL(for: open))
        defer { try? file.close() }
        let copies = try #require(await store.reviewProject(rootProject))
        #expect(copies.first { $0.id == edit.id }?.content == .dismissedChanges)
        #expect(copies.first { $0.id == missing.id }?.content == .unverified)
        #expect(copies.first { $0.id == invalid.id }?.content == .unverified)
        let held = try #require(copies.first { $0.id == open.id })
        #expect(held.inUse && !held.needsReview && !held.awaitingApproval)
        #expect(await store.inventory()?.pending == 3)
        try Data("new edit".utf8).write(to: store.localURL(for: edit))
        let next = try #require(await store.reviewProject(rootProject))
        #expect(next.first { $0.id == edit.id }?.content == .localChanges)
    }

    @Test func reviewDoesNotStartRetentionOrConflateInvalidationWithZero() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RemoteEditStore(rootURL: root)
        await store.finishMaintenance()
        let copy = try stageProjectCopy(store, "/srv/app/old")
        let url = store.localURL(for: copy)
        let past = Date(timeIntervalSinceNow: -RemoteEditStore.retention - 86_400)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: url.path)
        await store.finishManifestWrites()
        let before = try Data(contentsOf: store.manifestURL)
        let reader = RemoteEditStore(rootURL: root, performMaintenance: false)
        #expect(reader.maintenanceTask == nil)
        #expect(await reader.reviewProject(rootProject)?.first?.content == .unchanged)
        #expect(try Data(contentsOf: url) == Data("base".utf8))
        #expect(try Data(contentsOf: store.manifestURL) == before)
        let stale = await reader.reviewProject(rootProject) { reader.recordOpen(copy) }
        #expect(stale == nil)
        await reader.finishManifestWrites()
        try Data("unreadable".utf8).write(to: store.manifestURL)
        #expect(await reader.reviewProject(rootProject) == nil)
        let unavailable = RemoteEditStore(rootURL: root, performMaintenance: false)
        #expect(await unavailable.reviewProject(rootProject) == nil)
        #expect(try Data(contentsOf: store.manifestURL) == Data("unreadable".utf8))
    }
}

extension RemoteEditCoordinatorTests {
    @Test func projectReviewShowsDecisionsSeparatelyFromActivityAndDoesNotResolveThem() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let coordinator = fixture.coordinator
        let store = fixture.store
        let project = RemoteProject(workspaceID: UUID(), target: SSHTarget(host: "build-box"),
                                    directory: "/srv/app", usesAlias: true)
        let copy = try await coordinator.materialize(host: "build-box", remotePath: "/srv/app/main.rs")
        let downloaded = fixture.fake.transferCalls.count
        coordinator.pendingChecks[copy.id] = DispatchWorkItem {}
        let active = try #require(await store.reviewProject(project)?.first)
        #expect(active.inUse && !active.needsReview && !active.awaitingApproval)
        coordinator.pendingChecks[copy.id] = nil
        coordinator.uploadsInFlight.insert(copy.id)
        let moving = try #require(await store.reviewProject(project)?.first)
        #expect(moving.guidance == L10n.text("project.helpTransfer"))
        #expect(moving.transferring && !moving.awaitingApproval && !moving.conflict)
        coordinator.uploadsInFlight.remove(copy.id)
        let data = Data("local v2".utf8)
        try data.write(to: fixture.localCopyURL)
        coordinator.pendingUploads = [.init(copy: copy, contentDigest: RemoteEditStore.sha256Hex(data))]
        let pending = try #require(await store.reviewProject(project)?.first)
        #expect(pending.guidance == L10n.text("project.helpApproval"))
        #expect(pending.awaitingApproval && !pending.conflict && pending.content == .localChanges)
        coordinator.pendingConflicts = [.init(
            copy: copy, remoteDescription: "remote v2", atDownloadDescription: "remote v1", remoteDeleted: false)]
        let blocked = try #require(await store.reviewProject(project)?.first)
        #expect(blocked.guidance == L10n.text("project.helpConflict"))
        #expect(blocked.conflict && !blocked.awaitingApproval && blocked.needsReview)
        #expect(await store.inventory()?.pending == 1)
        #expect(coordinator.pendingConflicts.count == 1 && coordinator.pendingUploads.count == 1)
        #expect(fixture.fake.transferCalls.count == downloaded && fixture.fake.removed.isEmpty)
        #expect(try Data(contentsOf: fixture.localCopyURL) == data)
    }

    @Test func projectReviewEnforcesOneAggregateByteBudget() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.store
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "build-box"), directory: "/srv/app", usesAlias: true)
        let payload = Data(repeating: 0x41, count: 64)
        let digest = RemoteEditStore.sha256Hex(payload)
        for name in ["a.txt", "b.txt"] {
            let copy = store.recordDownload(
                host: "build-box", remotePath: "/srv/app/\(name)", remoteSize: 64, remoteMTime: 1,
                remoteDigest: digest)
            let url = store.localURL(for: copy)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: url)
        }
        await store.finishManifestWrites()
        let items = try #require(await store.reviewProject(project, limit: 80))
        #expect(items.count == 2)
        #expect(items.filter { $0.content == .unchanged }.count == 1)
        #expect(items.filter { $0.content == .unverified }.count == 1)
    }
}
