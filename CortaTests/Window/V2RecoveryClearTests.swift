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

@MainActor
struct V2RecoveryClearTests {
    enum Action: CaseIterable {
        case directories, recentHosts, workspaces, failedWorkspaceClear, disableRestore, droppedCopies, remoteCopies
    }

    private func drainBookmarks() async {
        await withCheckedContinuation { continuation in
            WorkspaceStore.bookmarkQueue.async { continuation.resume() }
        }
    }

    private func seedWorkspace(_ store: WorkspaceStore) async throws -> WorkspaceStore.Snapshot {
        let folder = store.directory.appendingPathComponent("project", isDirectory: true)
        try PrivateFile.createDirectory(at: folder)
        let record = WorkspaceDirectoryTests.workspace("Fixture", paths: [folder.path])
        let snapshot = try store.replace([record], reviewing: store.load())
        await drainBookmarks()
        return snapshot
    }

    private func seedDownload(_ store: RemoteEditStore) async throws -> URL {
        let bytes = Data("base".utf8)
        let copy = store.recordDownload(
            host: "build.invalid", remotePath: "/fixture/item", remoteSize: UInt64(bytes.count), remoteMTime: 1,
            remoteDigest: RemoteEditStore.sha256Hex(bytes))
        await store.finishManifestWrites()
        let file = store.localURL(for: copy)
        try store.secureCopy(at: file)
        try bytes.write(to: file)
        return file
    }

    @Test("Each clear changes only its own files in a populated store", arguments: Action.allCases)
    func clearScope(_ action: Action) async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspaces = WorkspaceStore(directory: root)
        let reviewed = try await seedWorkspace(workspaces)
        let bookmarks = root.appendingPathComponent("workspace-folders.plist")
        let directories = root.appendingPathComponent("directory-history.json")
        let hosts = root.appendingPathComponent("recent-hosts.json")
        try Data(#"[{"path":"/fixture/project","visitCount":2,"lastVisit":42}]"#.utf8).write(to: directories)
        try Data(#"{"version":1,"hosts":["build.invalid"]}"#.utf8).write(to: hosts)
        let restore = SessionRestore(directory: root)
        try Data("[]".utf8).write(to: restore.fileURL)
        restore.beginRestore()
        let copies = [restore.failedRestoreURL, restore.unreadRestoreURL, restore.downgradeRecoveryURL]
        for copy in copies { try Data(copy.lastPathComponent.utf8).write(to: copy) }
        let remote = RemoteEditStore(rootURL: root.appendingPathComponent("RemoteEdit"), performMaintenance: false)
        let edit = try await seedDownload(remote)
        // The local edit arrives after the cleanup preview offered this copy.
        let preview = action == .remoteCopies ? await remote.inventory() : nil
        try Data("edit".utf8).write(to: edit)
        let dropped = dropRoots(in: root).map { $0.appendingPathComponent("finished") }
        for file in dropped { try PrivateFile.write(Data("drop".utf8), to: file) }

        let files = copies + dropped + [
            directories, hosts, workspaces.fileURL, bookmarks, restore.fileURL, restore.markerURL,
            edit, remote.manifestURL,
        ]
        let before = try files.map { try Data(contentsOf: $0) }
        try await perform(action, root: root, reviewing: reviewed, remote: remote, preview: preview)
        await drainBookmarks()

        var removed: Set<URL> = []
        switch action {
        case .directories: removed = [directories]
        case .recentHosts: removed = [hosts]
        case .workspaces: removed = [bookmarks]
        case .disableRestore: removed = [restore.fileURL, restore.markerURL]
        case .droppedCopies: removed = Set(dropped)
        case .failedWorkspaceClear, .remoteCopies: break
        }
        for (file, bytes) in zip(files, before) {
            if removed.contains(file) {
                #expect(!FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)")
            } else if action == .workspaces && file == workspaces.fileURL {
                let cleared = workspaces.load()
                #expect(cleared.isWritable && cleared.records.isEmpty)
                #expect(try Data(contentsOf: file) != bytes)
            } else {
                #expect(try Data(contentsOf: file) == bytes, "\(file.lastPathComponent)")
            }
        }
    }

    private func dropRoots(in root: URL) -> [URL] {
        ["DroppedFiles", "SFTPDragStaging"].map { root.appendingPathComponent($0, isDirectory: true) }
    }

    private func perform(
        _ action: Action, root: URL, reviewing reviewed: WorkspaceStore.Snapshot,
        remote: RemoteEditStore, preview: RemoteEditStore.Inventory?
    ) async throws {
        switch action {
        case .directories:
            let file = root.appendingPathComponent("directory-history.json")
            let store = DirectoryHistoryStore(fileURL: file, loadsInBackground: true)
            await store.clear()
            #expect(store.isLoaded && store.history.entries.isEmpty && store.persistenceError == nil)
        case .recentHosts:
            let file = root.appendingPathComponent("recent-hosts.json")
            let store = RecentHostsStore(fileURL: file, loadsInBackground: true)
            await store.clear()
            #expect(store.isLoaded && store.targets.isEmpty && store.persistenceError == nil)
        case .workspaces:
            _ = try WorkspaceStore(directory: root).replace([], reviewing: reviewed)
        case .failedWorkspaceClear:
            var failing = WorkspaceStore(directory: root)
            failing.prepare = { _ in ENOSPC }
            #expect(throws: WorkspaceStore.Failure.writeFailed) { try failing.replace([], reviewing: reviewed) }
        case .disableRestore:
            SessionRestore(directory: root).clear()
        case .droppedCopies:
            FileDropStorage.removeUnpinned(in: dropRoots(in: root))
        case .remoteCopies:
            let offered = try #require(preview)
            try #require(offered.eligible.count == 1)
            let result = await remote.clean(offered)
            #expect(result.count == 0 && result.skipped == 1)
            #expect(await remote.inventory()?.pending == 1)
        }
    }

    @Test("A late successful host write cannot dismiss a more recent clear failure")
    func lateWriteAfterFailedClear() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("recent-hosts.json")
        let saved = root.appendingPathComponent("saved.json")
        let queue = DispatchQueue(label: "V2RecoveryClearTests.writes")
        let store = RecentHostsStore(fileURL: file, writeQueue: queue)
        let host = SSHTarget(host: "build.invalid")
        queue.suspend()
        store.record(host)
        queue.async {
            // Preserve the completed save, then block unlink at the live path.
            try? FileManager.default.moveItem(at: file, to: saved)
            try? PrivateFile.createDirectory(at: file)
        }
        let clear = Task { await store.clear() }
        await waitUntil("clear queued behind host save") { store.isClearing }
        queue.resume()
        // Finish the deletion synchronously before the main actor can apply
        // the result of the earlier save.
        store.flush()
        #expect(!store.isClearing && store.persistenceError != nil)
        await clear.value
        await store.waitForWrites()
        #expect(RecentHostsStore(fileURL: saved).targets == [host])
        #expect(store.targets == [host] && store.persistenceError != nil)
    }

    @Test("An old bookmark refresh cannot undo a clear or erase a later workspace's hints")
    func lateBookmarkCallbacksRespectBothRevisions() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(directory: root)
        let bookmarks = root.appendingPathComponent("workspace-folders.plist")
        let saved = try await seedWorkspace(store)
        let original = try Data(contentsOf: store.fileURL)
        try #require(FileManager.default.fileExists(atPath: bookmarks.path))
        let cleared = try store.replace([], reviewing: saved)
        let empty = try Data(contentsOf: store.fileURL)
        store.scheduleBookmarks(for: saved.records, revision: original)
        await drainBookmarks()
        #expect(!FileManager.default.fileExists(atPath: bookmarks.path))
        #expect(try Data(contentsOf: store.fileURL) == empty)

        let next = try store.replace(saved.records, reviewing: cleared)
        await drainBookmarks()
        let current = try Data(contentsOf: bookmarks)
        store.scheduleBookmarks(for: [], revision: empty)
        await drainBookmarks()
        #expect(try Data(contentsOf: bookmarks) == current)
        #expect(store.load() == next)
    }

    @Test("Clear waits for the initial read and protects unknown history bytes", arguments: [
        #"{"version":99}"#, "{truncated",
    ])
    func protectedHistorySurvivesClear(_ input: String) async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = root.appendingPathComponent("directory-history.json")
        let hosts = root.appendingPathComponent("recent-hosts.json")
        let bytes = Data(input.utf8)
        try bytes.write(to: directories)
        try bytes.write(to: hosts)

        let history = DirectoryHistoryStore(fileURL: directories, loadsInBackground: true)
        await history.clear()
        let recent = RecentHostsStore(fileURL: hosts, loadsInBackground: true)
        await recent.clear()
        let newer = input == #"{"version":99}"#
        #expect(history.isLoaded && recent.isLoaded)
        #expect(history.preservesNewerFile == newer)
        #expect(history.preservesUnreadableFile == !newer)
        #expect(recent.preservesNewerFile == newer)
        #expect(recent.preservesUnreadableFile == !newer)
        #expect(try Data(contentsOf: directories) == bytes)
        #expect(try Data(contentsOf: hosts) == bytes)
    }
}
