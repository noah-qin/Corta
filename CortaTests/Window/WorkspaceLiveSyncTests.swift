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

@MainActor
@Suite(.serialized)
struct WorkspaceLiveSyncTests {
    let root = URL(fileURLWithPath: "/private/tmp/LiveSync-\(UUID())", isDirectory: true)
    var store: WorkspaceStore { WorkspaceStore(directory: root.appendingPathComponent("Data")) }
    let frame = CGRect(x: 8, y: 8, width: 1_080, height: 690)

    func folder(_ name: String) -> String {
        root.appendingPathComponent(name).path
    }

    func prepare() throws -> WorkspaceCoordinator {
        for path in ["build", "docs"] {
            try PrivateFile.createDirectory(at: root.appendingPathComponent(path))
        }
        let coordinator = WorkspaceCoordinator(store: store)
        coordinator.autoSaveDelay = 0.05
        coordinator.install(store.load())
        coordinator.finishStartup()
        return coordinator
    }

    func clean() {
        // Queue cleanup behind the last write for this test's unique directory.
        // A concurrent review can synchronously recheck its UI on the main actor.
        WorkspaceStore.writeQueue.async { [root] in
            try? FileManager.default.removeItem(at: root)
        }
    }

    func open(
        _ states: [WindowState], coordinator: WorkspaceCoordinator, workspace: UUID? = nil
    ) -> TerminalWindowController {
        let source = TerminalWindowController(setup: .init(restore: states[0], deferRestoredShellSpawn: true))
        source.restoreTabs(states.dropFirst(), selectedIndex: states.firstIndex { $0.isSelectedTab == true })
        if let workspace { #expect(coordinator.bind(workspace, to: source)) }
        source.showWindow(nil)
        return source
    }

    func close(_ source: TerminalWindowController, coordinator: WorkspaceCoordinator) {
        coordinator.detach(source)
        source.tabs.forEach { $0.split.teardown() }
        source.window?.close()
    }

    func seed(_ record: Workspace, coordinator: WorkspaceCoordinator) throws {
        let next = try store.replace(coordinator.snapshot.records + [record], reviewing: coordinator.snapshot)
        coordinator.install(next)
    }

    func flush(_ source: TerminalWindowController, coordinator: WorkspaceCoordinator) async {
        let group = DispatchGroup()
        coordinator.flushAutoSave(for: source, completion: group)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .main) {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    @Test func storeUpdateRecordPreservesRenameSkipsNoOpAndRefusesDeletedOrCorrupt() throws {
        defer { clean() }
        let coordinator = try prepare()
        let id = UUID()
        let original = try Workspace(
            id: id,
            name: "Dev",
            size: .init(width: 960, height: 600),
            tabs: [WorkspaceTab(customTitle: "Main", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(root.path))))],
            selectedTabIndex: 0
        ).checked()
        try seed(original, coordinator: coordinator)

        let beforeData = try Data(contentsOf: store.fileURL)
        let unchanged = try store.updateRecord(id, apply: { $0 })
        #expect(unchanged?.records == [original])
        #expect(try Data(contentsOf: store.fileURL) == beforeData)

        // Rename on disk concurrently; updateRecord must preserve the new name.
        var renamed = original
        renamed.name = "RenamedOnDisk"
        _ = try store.replace([renamed], reviewing: coordinator.snapshot)

        let merged = try #require(try store.updateRecord(id, apply: { current in
            var next = current
            next.name = "StaleName"
            next.size = .init(width: 1_200, height: 720)
            return next
        }))
        #expect(merged[id]?.name == "RenamedOnDisk")
        #expect(merged[id]?.size == .init(width: 1_200, height: 720))

        // Deleted workspace on disk must not be resurrected.
        _ = try store.replace([], reviewing: merged)
        let missing = try store.updateRecord(id, apply: { $0 })
        #expect(missing == nil)
        #expect(store.load().records.isEmpty)

        // Corrupt file must not be overwritten.
        let corrupt = Data("not json".utf8)
        try corrupt.write(to: store.fileURL)
        #expect(try store.updateRecord(id, apply: { $0 }) == nil)
        #expect(try Data(contentsOf: store.fileURL) == corrupt)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func autoSavePersistsTabsTitlesResizeDirectoryAndFlushOnClose() async throws {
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
        var closed = false
        defer { if !closed { close(source, coordinator: coordinator) } }

        let firstPane = try #require(source.tabs[0].split.focusedPane)
        await waitUntil("initial shell ready") { firstPane.isOperable }

        // Add a second tab with custom title and change directory in the first pane.
        let secondTab = source.addTab(setup: .init(workingDirectory: folder("docs")))
        secondTab.customTitle = "Docs"
        await waitUntil("second shell ready") { secondTab.split.focusedPane?.isOperable == true }
        _ = firstPane.session?.write(Array("cd build\n".utf8))
        await waitUntil("first pane cd build") { firstPane.workspaceProposal.directory == folder("build") }

        source.window?.setContentSize(NSSize(width: 980, height: 620))
        coordinator.scheduleAutoSave(for: source)
        await waitUntil("auto-save persists tabs, title, size, and cwd") {
            guard let saved = store.load()[record.id] else { return false }
            return saved.tabs.count == 2
                && saved.tabs[1].customTitle == "Docs"
                && saved.selectedTabIndex == 1
                && saved.tabs[0].layout.panes.first?.start == .localDirectory(folder("build"))
                && saved.size.width == 980
                && saved.size.height == 620
        }

        // Verify tab/pane IDs are stamped onto the live window.
        let saved = try #require(store.load()[record.id])
        await waitUntil("tab and pane IDs stamped") {
            source.tabs.map(\.workspaceTabID) == saved.tabs.map(\.id) && !secondTab.isWorkspaceImport
        }

        // Pending change flushed immediately before detach/close.
        secondTab.customTitle = "Reference"
        await flush(source, coordinator: coordinator)
        close(source, coordinator: coordinator)
        closed = true

        let afterClose = try #require(store.load()[record.id])
        #expect(afterClose.tabs.count == 2)
        #expect(afterClose.tabs[1].customTitle == "Reference")
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func preservesPendingCardsOverridesManualSlotsAndMappedDirectory() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let missingPath = folder("unmounted")
        let mappedPath = folder("build")
        let remoteFallback = folder("docs")
        let record = try Workspace(
            id: UUID(),
            name: "Mixed",
            size: .init(width: frame.width, height: frame.height),
            tabs: [
                WorkspaceTab(customTitle: "Offline", layout: .pane(WorkspacePane(
                    isFocused: true, start: .localDirectory(missingPath)))),
                WorkspaceTab(customTitle: "Remote", layout: .pane(WorkspacePane(
                    isFocused: true, start: .manualRemote(fallbackDirectory: remoteFallback)))),
                WorkspaceTab(customTitle: "Preset", layout: .pane(WorkspacePane(
                    isFocused: true, start: .manualPreset(fallbackDirectory: nil)))),
                WorkspaceTab(customTitle: "Mapped", layout: .pane(WorkspacePane(
                    isFocused: true, start: .mapped(.local, mappedPath)))),
            ],
            selectedTabIndex: 0
        ).checked()
        try seed(record, coordinator: coordinator)
        let source = open(record.manualStates(frame: frame), coordinator: coordinator, workspace: record.id)
        defer { close(source, coordinator: coordinator) }

        // Start a one-time local shell on the remote pane.
        let remotePane = try #require(source.tabs[1].split.focusedPane)
        remotePane.startWorkspaceShell(in: root.path)
        await waitUntil("remote pane one-time local shell") { remotePane.isOperable }
        #expect(remotePane.workspaceLocalOverride)

        // Start the mapped pane in its mapped directory.
        let mappedPane = try #require(source.tabs[3].split.focusedPane)
        mappedPane.startWorkspaceShell(in: mappedPath)
        await waitUntil("mapped pane shell") { mappedPane.isOperable }
        #expect(mappedPane.workspaceMappedStart == .mapped(.local, mappedPath))

        // Trigger a real change (window size) so auto-save writes.
        source.window?.setContentSize(NSSize(width: 900, height: 550))
        await flush(source, coordinator: coordinator)

        let saved = try #require(store.load()[record.id])
        #expect(saved.panes[0].start == .localDirectory(missingPath))
        #expect(saved.panes[1].start == .manualRemote(fallbackDirectory: remoteFallback))
        #expect(saved.panes[2].start == .manualPreset(fallbackDirectory: nil))
        #expect(saved.panes[3].start == .mapped(.local, mappedPath))

        // Moving the mapped pane to a different directory converts it to a plain local directory.
        _ = mappedPane.session?.write(Array("cd ../docs\n".utf8))
        await waitUntil("mapped pane cd ../docs") {
            mappedPane.workspaceProposal.directory == folder("docs")
        }
        await flush(source, coordinator: coordinator)
        let updated = try #require(store.load()[record.id])
        #expect(updated.panes[3].start == .localDirectory(folder("docs")))
        #expect(!updated.panes[3].start.isMapped)
    }

    @Test func mergeSavesImportedTabsOnReceiverAndKeepsClosedSourceLayout() async throws {
        defer { clean() }
        let coordinator = try prepare()
        let first = try Workspace(
            id: UUID(),
            name: "Dev",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Dev", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(root.path))))],
            selectedTabIndex: 0
        ).checked()
        let second = try Workspace(
            id: UUID(),
            name: "Search",
            size: .init(width: frame.width, height: frame.height),
            tabs: [WorkspaceTab(customTitle: "Search", layout: .pane(WorkspacePane(
                isFocused: true, start: .localDirectory(folder("docs")))))],
            selectedTabIndex: 0
        ).checked()
        try seed(first, coordinator: coordinator)
        try seed(second, coordinator: coordinator)

        let dev = open(first.manualStates(frame: frame), coordinator: coordinator, workspace: first.id)
        let search = open(second.manualStates(frame: frame), coordinator: coordinator, workspace: second.id)
        defer {
            close(dev, coordinator: coordinator)
            close(search, coordinator: coordinator)
        }

        let plan = try #require(WorkspaceMerge(receiver: dev, windows: [dev, search]))
        #expect(dev.completeMerge(plan, choice: .all, windows: [dev, search]))
        await flush(dev, coordinator: coordinator)

        let reloaded = store.load()
        #expect(reloaded[first.id]?.tabs.count == 2)
        #expect(reloaded[first.id]?.tabs.map(\.customTitle) == ["Dev", "Search"])
        #expect(reloaded[second.id] == second)
    }
}
