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

        var failures: [String] = []
        // Rename Alpha -> Beta
        try await coordinator.apply(.rename(first.id, "Beta"), reviewing: snap)
        snap = coordinator.snapshot
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(
            restoring: first, expected: "Beta", in: undo, using: coordinator, onFailure: { failures.append($0) })
        undo.endUndoGrouping()

        // Rename Beta -> Gamma
        var beta = first
        beta.name = "Beta"
        try await coordinator.apply(.rename(first.id, "Gamma"), reviewing: snap)
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(
            restoring: beta, expected: "Gamma", in: undo, using: coordinator, onFailure: { failures.append($0) })
        undo.endUndoGrouping()

        undo.undo() // Gamma -> Beta
        undo.undo() // Beta -> Alpha, while the first write is still pending.
        let last = try #require(coordinator.renameTasks[first.id])
        await last.value
        #expect(failures.isEmpty)
        #expect(coordinator.renameTasks[first.id] == nil)
        #expect(coordinator.renameTaskVersions[first.id] == nil)
        #expect(undo.canRedo)
        #expect(coordinator.snapshot[first.id]?.name == "Alpha")
        let reloaded = store.load()
        #expect(reloaded.records.map(\.id) == [first.id, second.id])
        #expect(reloaded[first.id]?.name == "Alpha")
        #expect(reloaded[second.id]?.name == "Other")

        undo.redo()
        let redo = try #require(coordinator.renameTasks[first.id])
        await redo.value
        #expect(store.load()[first.id]?.name == "Beta")
        undo.undo()
        let undoAgain = try #require(coordinator.renameTasks[first.id])
        await undoAgain.value
        #expect(store.load()[first.id]?.name == "Alpha")
        #expect(coordinator.snapshot[first.id]?.name == "Alpha")
        #expect(failures.isEmpty)
        #expect(coordinator.renameTasks.isEmpty && coordinator.renameTaskVersions.isEmpty)

        try await verifyRapidRoundTrip(undo, coordinator: coordinator, id: first.id)
        #expect(failures.isEmpty)
    }

    private func verifyRapidRoundTrip(_ undo: UndoManager, coordinator: WorkspaceCoordinator, id: UUID) async throws {
        undo.redo() // Alpha -> Beta
        undo.redo() // Beta -> Gamma
        undo.undo() // Gamma -> Beta
        undo.undo() // Beta -> Alpha, before the first redo starts writing.
        let last = try #require(coordinator.renameTasks[id])
        await last.value
        #expect(coordinator.snapshot[id]?.name == "Alpha")
        #expect(coordinator.store.load()[id]?.name == "Alpha")
        #expect(coordinator.autoSaveSuspensionCount == 0)
        #expect(coordinator.renameTasks.isEmpty && coordinator.renameTaskVersions.isEmpty)
        #expect(undo.canRedo && !undo.canUndo)
    }
}
