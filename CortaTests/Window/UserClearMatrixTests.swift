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
import Foundation
import Testing

@testable import Corta

@MainActor
struct UserClearMatrixTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-clear-mat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("clearing workspaces removes stale or corrupt workspace-folders.plist")
    func clearingWorkspacesRemovesBookmarkPlist() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let bookmarkURL = dir.appendingPathComponent("workspace-folders.plist")
        try Data("not-a-plist".utf8).write(to: bookmarkURL)

        let cleared = try store.replace([], reviewing: store.load())
        #expect(cleared.records.isEmpty)
        await withCheckedContinuation { continuation in
            WorkspaceStore.bookmarkQueue.async { continuation.resume() }
        }
        #expect(!FileManager.default.fileExists(atPath: bookmarkURL.path))
    }

    @Test("SessionRestore.clear removes live state and marker while preserving recovery copies")
    func sessionRestoreClearPreservesRecoveryCopies() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        try Data("[]".utf8).write(to: store.fileURL)
        store.beginRestore()
        let failed = Data("failed-copy".utf8)
        let unread = Data("unread-copy".utf8)
        let preV2 = Data("prev2-copy".utf8)
        try failed.write(to: store.failedRestoreURL)
        try unread.write(to: store.unreadRestoreURL)
        try preV2.write(to: store.downgradeRecoveryURL)

        store.clear()

        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(!store.previousRestoreFailed)
        #expect(try Data(contentsOf: store.failedRestoreURL) == failed)
        #expect(try Data(contentsOf: store.unreadRestoreURL) == unread)
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == preV2)
    }

    @Test("WorkspaceBrowser does not offer Save Current Window for a private window")
    func workspaceBrowserHidesSaveForPrivateWindow() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let coordinator = WorkspaceCoordinator(store: store)
        coordinator.install(store.load())

        let controller = TerminalWindowController(setup: SplitViewController.Setup(isPrivate: true))
        let window = try #require(controller.window)
        let browser = WorkspaceBrowser(coordinator: coordinator, host: window)
        browser.refresh(reset: true)
        #expect(browser.selection.footer == nil)
        window.close()
    }
}
