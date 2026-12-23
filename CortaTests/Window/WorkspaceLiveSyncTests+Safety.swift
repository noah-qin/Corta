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
import CortaTerminal
import Foundation
import Testing

@testable import Corta

extension WorkspaceLiveSyncTests {
    @Test func remoteAndPresetPanesNeverLeakHostsOrCommands() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let record = try Workspace(
            id: UUID(),
            name: "Secrets",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Tab", layout: .split(
                vertical: true, position: 0.5,
                first: .pane(WorkspacePane(isFocused: true, start: .localDirectory(root.path))),
                second: .pane(WorkspacePane(isFocused: false, start: .localDirectory(root.path)))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        let children = source.tabs[0].split.panesInLayoutOrder
        let host = try #require(SSHTarget(key: "fixture@private.invalid:2222"))
        children[0].pendingWorkspaceStart = nil
        children[0].preset = SSHDestination.preset(for: host)
        var preset = Preset(name: "sensitive-preset")
        preset.shell = "/usr/bin/ssh"
        preset.arguments = ["other.invalid"]
        preset.environment = ["HIDDEN": "environment-marker"]
        children[1].pendingWorkspaceStart = nil
        children[1].preset = preset

        await flush(source, coordinator: coordinator)

        let saved = try #require(store.load()[record.id])
        #expect(saved.panes.map(\.start.kind) == [.remote, .preset])
        #expect(saved.panes.allSatisfy { $0.start.directory == nil })
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for token in ["private.invalid", "sensitive-preset", "other.invalid",
                      "/usr/bin/ssh", "environment-marker", "HIDDEN"] {
            #expect(!text.contains(token))
        }
    }

    @Test func updateRecordNeverCreatesMissingDirectoryOrFile() throws {
        defer { clean() }
        let missingDir = root.appendingPathComponent("NeverCreated")
        let missingStore = WorkspaceStore(directory: missingDir)
        #expect(try missingStore.updateRecord(UUID(), apply: { $0 }) == nil)
        #expect(!FileManager.default.fileExists(atPath: missingDir.path))
        #expect(!FileManager.default.fileExists(atPath: missingStore.fileURL.path))
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func homeOnceOnOfflineLocalCardPreservesSavedPath() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let missingPath = folder("unmounted-drive")
        let record = try Workspace(
            id: UUID(),
            name: "Offline",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Work", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(missingPath))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        let pane = try #require(source.tabs[0].split.focusedPane)
        #expect(pane.startWorkspaceShell(in: NSHomeDirectory(), oneTimeOverride: true))
        await waitUntil("home once shell ready") { pane.isOperable }
        #expect(pane.workspaceLocalOverride)

        source.window?.setContentSize(NSSize(width: 920, height: 580))
        await flush(source, coordinator: coordinator)
        let saved = try #require(store.load()[record.id])
        #expect(saved.panes[0].start == .localDirectory(missingPath))
    }

    @Test func handTypedSSHAndUnverifiedInheritedDirectoryAreSafe() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let record = try Workspace(
            id: UUID(),
            name: "Safety",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Local", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(root.path))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        // Hand-typed ssh in a local pane preserves its saved local directory.
        let savedLocal = WorkspacePane(isFocused: true, start: .localDirectory(root.path))
        let sshResult = WorkspaceLiveSync.resolveStart(
            pending: nil,
            localOverride: false,
            imported: false,
            isHandTypedRemote: true,
            proposal: .init(.manualRemote(fallbackDirectory: nil)),
            saved: savedLocal)
        #expect(sshResult == .localDirectory(root.path))

        // New pane with unverified inheritedWorkingDirectory and no live session
        // must become .chooseDirectory rather than persisting an unverified path.
        let unverifiedTab = source.addTab(setup: .init(restore: WindowState(
            frame: .init(frame), layout: .pane(directory: nil, isFocused: true)), deferRestoredShellSpawn: true))
        let unverifiedPane = try #require(unverifiedTab.split.focusedPane)
        unverifiedPane.inheritedWorkingDirectory = folder("unverified-path")

        await flush(source, coordinator: coordinator)
        let saved = try #require(store.load()[record.id])
        #expect(saved.tabs[0].layout.panes[0].start == .localDirectory(root.path))
        #expect(saved.tabs[1].layout.panes[0].start == .chooseDirectory)
    }

    @Test func importedManualPendingPaneStripsFallbackOnAutoSave() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let record = try Workspace(
            id: UUID(),
            name: "Receiver",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Main", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(root.path))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        let slot = WorkspaceSlot(pending: .manualRemote(fallbackDirectory: folder("docs")), imported: true)
        let importedTab = source.addTab(setup: .init(restore: WindowState(
            frame: .init(frame), layout: .pane(directory: nil, isFocused: true, workspace: slot)),
            deferRestoredShellSpawn: true))
        importedTab.isWorkspaceImport = true
        importedTab.split.focusedPane?.isWorkspaceImport = true

        await flush(source, coordinator: coordinator)
        let saved = try #require(store.load()[record.id])
        #expect(saved.tabs.count == 2)
        #expect(saved.tabs[1].layout.panes[0].start == .manualRemote(fallbackDirectory: nil))
    }

    @Test func suspendAndResumeAutoSavePreventStaleRename() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let record = try Workspace(
            id: UUID(),
            name: "Dev",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Main", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(root.path))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        coordinator.suspendAutoSave()
        let before = coordinator.snapshot
        source.tabs[0].customTitle = "Edited"
        coordinator.scheduleAutoSave(for: source)
        coordinator.flushAutoSave(for: source)
        try await Task.sleep(for: .milliseconds(120))
        // Snapshot must not have mutated while suspended, so rename succeeds.
        #expect(coordinator.snapshot == before)
        try await coordinator.apply(.rename(record.id, "Renamed"), reviewing: before)
        coordinator.resumeAutoSave()
        await waitUntil("deferred auto-save runs after resume and keeps new name") {
            let saved = store.load()[record.id]
            return saved?.name == "Renamed" && saved?.tabs[0].customTitle == "Edited"
        }
    }

    @Test func relocateOpenWorkspaceDetachesLiveWindow() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let oldRoot = folder("old")
        let newRoot = folder("new")
        try PrivateFile.createDirectory(at: URL(fileURLWithPath: oldRoot))
        try PrivateFile.createDirectory(at: URL(fileURLWithPath: newRoot))
        let record = try Workspace(
            id: UUID(),
            name: "MoveMe",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Main", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(oldRoot))))],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        let review = try #require(WorkspaceMappingReview(record, coordinator: coordinator, relocating: true))
        review.source = oldRoot
        review.target = newRoot
        await review.preview()
        let relocated = try await review.commit()
        #expect(coordinator.owner(record.id) == nil)
        #expect(source.workspaceID == nil)
        #expect(store.load()[record.id]?.startPaths == relocated.startPaths)
    }
}
