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
import Testing

@testable import Corta

// Share the serialized suite with the quit deadlines. Holding the workspace
// write queue in a parallel suite can time out an unrelated termination save.
extension WorkspaceLiveSyncTests {
    private func renamedFixture(
        _ manager: WorkspaceCoordinator, onFailure: @escaping (String) -> Void
    ) throws -> (TerminalWindowController, UndoManager) {
        manager.finishStartup()
        let source = try openFixture("Dev", in: manager)
        let first = try #require(manager.snapshot.records.first)
        var renamed = first
        renamed.name = "Lab"
        manager.install(try store.replace([renamed], reviewing: manager.snapshot))
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        WorkspaceManagement.registerRename(restoring: first, expected: renamed.name,
                                           in: undo, using: manager, onFailure: onFailure)
        undo.endUndoGrouping()
        return (source, undo)
    }

    @Test func externalRenameDuringUndoRefreshesTheOwnerWithoutLeavingRedo() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let manager = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        var failures: [String] = []
        let (source, undo) = try renamedFixture(manager) { failures.append($0) }
        defer { close(source, coordinator: manager) }
        let id = try #require(source.workspaceID)
        let initial = manager.snapshot
        var later = try #require(initial[id])
        later.name = "Later"
        let external = try store.replace([later], reviewing: initial)
        let bytes = try Data(contentsOf: store.fileURL)
        _ = try store.replace(initial.records, reviewing: external)
        manager.didInstall = { [weak source] in source?.updateWorkspaceToolbar(hasRecords: $0) }
        undo.undo()
        await waitUntil("undo reached temporary file") { gate.isWriting }
        #expect(manager.autoSaveSuspensionCount == 1)
        // Simulate a non-cooperating external writer before the final revision check.
        try bytes.write(to: store.fileURL, options: .atomic)
        gate.resume()
        await waitUntil("undo refreshed from disk") { manager.autoSaveSuspensionCount == 0 }
        #expect(!undo.canRedo && !undo.canUndo)
        #expect(failures == [L10n.text("workspace.renameConflict")])
        #expect(manager.snapshot == external && store.load() == external)
        #expect(source.workspaceName == "Later")
        #expect(source.window?.title.hasPrefix("Later — ") == true)
        #expect(source.workspaceButton?.toolTip?.contains("Later") == true)
        #expect(manager.items(from: nil).first?.record.name == "Later")
    }

    @Test func inFlightLayoutSaveWinsOverStaleUndo() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let manager = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        var failures: [String] = []
        let (source, undo) = try renamedFixture(manager) { failures.append($0) }
        defer { close(source, coordinator: manager) }
        let id = try #require(source.workspaceID)
        source.tabs[0].customTitle = "Saved"
        manager.flushAutoSave(for: source)
        await waitUntil("layout writing") { gate.isWriting }
        undo.undo()
        #expect(manager.autoSaveSuspensionCount == 1)
        gate.resume()
        await waitUntil("layout saved and undo rejected") {
            manager.autoSaveSuspensionCount == 0 && manager.writingAutoSaves.isEmpty
        }
        #expect(failures == [L10n.text("workspace.renameConflict")])
        #expect(!undo.canRedo && !undo.canUndo)
        #expect(manager.snapshot == store.load() && manager.snapshot[id]?.name == "Lab")
        #expect(manager.snapshot[id]?.tabs.first?.customTitle == "Saved")
    }

    @Test func redoDuringUndoWaitsForTheWriteAndResumesDeferredLayoutSave() async throws {
        defer { clean() }
        let gate = WriteGate()
        defer { gate.resume() }
        let manager = WorkspaceCoordinator(store: gate.blockFirstWrite(in: store))
        var failures: [String] = []
        let (source, undo) = try renamedFixture(manager) { failures.append($0) }
        defer { close(source, coordinator: manager) }
        let id = try #require(source.workspaceID)
        manager.suspendAutoSave()
        undo.undo()
        await waitUntil("undo writing") { gate.isWriting }
        source.tabs[0].customTitle = "Edited"
        manager.scheduleAutoSave(for: source)
        #expect(manager.flushAutoSave(for: source) == nil)
        #expect(manager.deferredAutoSaves.contains(id) && manager.autoSaveSuspensionCount == 2)
        undo.redo()
        gate.resume()
        await waitUntil("queued redo") { manager.autoSaveSuspensionCount == 1 }
        #expect(undo.canUndo && !undo.canRedo && failures.isEmpty)
        #expect(manager.snapshot == store.load() && source.workspaceName == "Lab")
        #expect(manager.snapshot[id]?.tabs.first?.customTitle == "A")
        manager.resumeAutoSave()
        #expect(manager.autoSaveSuspensionCount == 0 && manager.deferredAutoSaves.isEmpty)
        #expect(manager.pendingAutoSaves[id] != nil)
        manager.flushAutoSave(for: source)
        await waitUntil("layout installed") { manager.writingAutoSaves.isEmpty }
        #expect(manager.snapshot == store.load() && manager.snapshot[id]?.name == "Lab")
        #expect(manager.snapshot[id]?.tabs.first?.customTitle == "Edited")
    }
}
