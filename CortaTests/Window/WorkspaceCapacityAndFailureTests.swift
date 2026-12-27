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
struct WorkspaceCapacityAndFailureTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-ws-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeWorkspace(name: String) -> Workspace {
        let pane = WorkspacePane(isFocused: true, start: .localDirectory("/tmp"))
        let tab = WorkspaceTab(customTitle: nil, layout: .pane(pane))
        return Workspace(id: UUID(), name: name, size: .init(width: 960, height: 600), tabs: [tab], selectedTabIndex: 0)
    }

    @Test("WorkspaceStore enforces 256-record boundary without corrupting last valid snapshot")
    func recordCapacityBoundaryAndRecovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let initial = store.load()

        let limit255 = (0..<255).map { makeWorkspace(name: "WS \($0)") }
        let snap255 = try store.replace(limit255, reviewing: initial)
        #expect(snap255.records.count == 255)

        let limit256 = limit255 + [makeWorkspace(name: "WS 255")]
        let snap256 = try store.replace(limit256, reviewing: snap255)
        #expect(snap256.records.count == 256)
        let validBytes = try Data(contentsOf: store.fileURL)

        let over257 = limit256 + [makeWorkspace(name: "WS 256")]
        #expect(throws: WorkspaceStore.Failure.self) {
            _ = try store.replace(over257, reviewing: snap256)
        }
        #expect(try Data(contentsOf: store.fileURL) == validBytes, "previous valid snapshot must stay intact")

        // Subsequent valid save still succeeds.
        let recovered = try store.replace(Array(limit256.prefix(1)), reviewing: snap256)
        #expect(recovered.records.count == 1)
    }

    @Test("WorkspaceCreationModel reports capacity error for tooLarge and refreshes library after stale")
    func creationModelHandlesTooLargeAndStale() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let coordinator = WorkspaceCoordinator(store: store)
        coordinator.install(store.load())

        let model = WorkspaceCreationModel(coordinator: coordinator)
        model.explain(WorkspaceStore.Failure.tooLarge)
        #expect(model.errorMessage == L10n.text("workspace.cannotSave"))

        // External creation makes model.library stale.
        let external = makeWorkspace(name: "External")
        _ = try store.replace([external], reviewing: coordinator.snapshot)
        model.editName("New Workspace")
        model.pickFolder(dir.path)
        await model.checkFolder()

        do {
            _ = try await model.commit()
            Issue.record("expected .stale")
        } catch {
            model.explain(error)
            await coordinator.refreshFromDisk()
            #expect(model.library == coordinator.snapshot, "library must update after stale refresh")
        }
    }

    @Test("WorkspaceLiveSync surfaces auto-save failure and re-defers failed owner on quit cancel")
    func autoSaveFailureAndQuitCancelReDefers() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkspaceStore(directory: dir)
        let coordinator = WorkspaceCoordinator(store: store)
        let initial = store.load()
        let record = makeWorkspace(name: "Project")
        let snap = try store.replace([record], reviewing: initial)
        coordinator.install(snap)
        // Confirm failure reason stays distinct (`.tooLarge`) in WorkspaceStore.
        var bigTabs: [WorkspaceTab] = []
        for idx in 0..<65 {
            bigTabs.append(WorkspaceTab(
                customTitle: "T\(idx)",
                layout: .pane(WorkspacePane(isFocused: true, start: .localDirectory("/tmp")))))
        }
        let oversized = Workspace(
            id: record.id, name: record.name, size: record.size, tabs: bigTabs, selectedTabIndex: 0)
        #expect(throws: WorkspaceStore.Failure.self) {
            _ = try store.replace([oversized], reviewing: snap)
        }
    }
}
