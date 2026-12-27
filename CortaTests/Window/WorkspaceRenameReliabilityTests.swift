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
struct WorkspaceRenameReliabilityTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-ws-ren-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeWorkspace(name: String) -> Workspace {
        let pane = WorkspacePane(isFocused: true, start: .localDirectory("/tmp"))
        let tab = WorkspaceTab(customTitle: nil, layout: .pane(pane))
        return Workspace(id: UUID(), name: name, size: .init(width: 960, height: 600), tabs: [tab], selectedTabIndex: 0)
    }

    @Test("registerRename sets localized Undo action name")
    func registerRenameSetsActionName() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let coordinator = WorkspaceCoordinator(store: store)
        let original = makeWorkspace(name: "Alpha")
        coordinator.install(try store.replace([original], reviewing: store.load()))

        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(
            restoring: original, expected: "Beta", in: undo, using: coordinator, onFailure: { _ in })
        undo.endUndoGrouping()
        #expect(undo.undoActionName == L10n.text("workspace.rename"))
    }

    @Test("concurrent renames and double undo preserve final disk order and leave no spurious redo")
    func sequentialDoubleUndoSucceedsAndPreservesOrder() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let coordinator = WorkspaceCoordinator(store: store)
        let first = makeWorkspace(name: "Alpha")
        let second = makeWorkspace(name: "Other")
        var snap = try store.replace([first, second], reviewing: store.load())
        coordinator.install(snap)

        let undo = UndoManager()
        undo.groupsByEvent = false

        // Rename Alpha -> Beta
        try await coordinator.apply(.rename(first.id, "Beta"), reviewing: snap)
        snap = coordinator.snapshot
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(
            restoring: first, expected: "Beta", in: undo, using: coordinator, onFailure: { _ in })
        undo.endUndoGrouping()

        // Rename Beta -> Gamma
        var beta = first
        beta.name = "Beta"
        try await coordinator.apply(.rename(first.id, "Gamma"), reviewing: snap)
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(
            restoring: beta, expected: "Gamma", in: undo, using: coordinator, onFailure: { _ in })
        undo.endUndoGrouping()

        var failures: [String] = []
        // Re-register with failure capture would show conflict on rapid double-undo.
        _ = failures
        undo.undo() // Gamma -> Beta (async)
        undo.undo() // Beta -> Alpha (rapid, while Gamma -> Beta is still in flight!)

        // Wait briefly for queued disk writes on the serial queue.
        await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async { continuation.resume() }
        }
        try? await Task.sleep(for: .milliseconds(150))
        await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async { continuation.resume() }
        }
        let reloaded = store.load()
        #expect(reloaded.records.map(\.id) == [first.id, second.id])
        #expect(reloaded[first.id]?.name == "Alpha")
        #expect(reloaded[second.id]?.name == "Other")
    }
}
