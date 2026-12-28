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
import Testing

@testable import Corta

@MainActor
@Suite(.serialized, .workspaceKeysSerialized)
struct WorkspaceRecoveryTests {
    let frame = CGRect(x: 50, y: 50, width: 1_080, height: 690)
    let remote = WorkspacePaneStart.manualRemote(fallbackDirectory: "/tmp")
    let preset = WorkspacePaneStart.manualPreset(fallbackDirectory: nil)

    func record(_ layout: WorkspaceLayout) -> Workspace {
        Workspace(name: "Release", size: .init(width: frame.width, height: frame.height),
                  tabs: [.init(customTitle: "Publish", layout: layout)], selectedTabIndex: 0)
    }

    func pane(_ start: WorkspacePaneStart, focus: Bool = false) -> WorkspaceLayout {
        .pane(WorkspacePane(isFocused: focus, start: start))
    }

    func open(_ record: Workspace) -> TerminalWindowController {
        let states = record.manualStates(frame: frame)
        let controller = TerminalWindowController(setup: .init(restore: states[0], deferRestoredShellSpawn: true))
        controller.workspaceID = record.id
        controller.restoreTabs(states.dropFirst(), selectedIndex: record.selectedTabIndex)
        controller.showWindow(nil)
        return controller
    }

    func close(_ controller: TerminalWindowController) {
        controller.tabs.forEach { $0.split.teardown() }
        controller.window?.close()
    }

    @Test func checksEveryTabAtTheCurrentFontAndRecomputesForRetry() throws {
        let leaf = pane(remote, focus: true)
        let pair = WorkspaceLayout.split(vertical: true, position: 0.95, first: leaf, second: pane(preset))
        var example = record(leaf)
        example.tabs.append(.init(customTitle: "Behind", layout: pair))
        example.size = .init(width: 3_000, height: 1)
        let small = CGRect(x: -1_200, y: 24, width: 840, height: 670)
        let large = CGSize(width: 26, height: 40)
        let oversized = WorkspaceGeometry(example, visible: small, cell: large, chrome: 42, statusBar: 20)
        #expect(oversized.problems.map(\.title) == ["Behind"])
        #expect(try #require(oversized.problems.first).minimum.width > small.width)
        let retry = WorkspaceGeometry(
            example, visible: small, cell: .init(width: 9, height: 18), chrome: 42, statusBar: 20)
        #expect(retry.problems.isEmpty)
        #expect(retry.frame.midX == small.midX && retry.frame.midY == small.midY)
        #expect(retry.frame.width == small.width)
        #expect(retry.frame.height >= 5 * 18 + 42 + 20 + PaneHeader.height)
        let moved = WorkspaceGeometry(
            example, visible: frame.insetBy(dx: -200, dy: -200), cell: large, chrome: 42, statusBar: 20)
        #expect(moved.problems.isEmpty)
        #expect(example.size.width == 3_000 && example.tabs.count == 2)
        var fitting = record(leaf)
        fitting.size = .init(width: 900, height: 600)
        let opened = WorkspaceGeometry(
            fitting, visible: CGRect(x: 0, y: 0, width: 1_400, height: 900),
            cell: .init(width: 9, height: 18), chrome: 42, statusBar: 0)
        #expect(opened.problems.isEmpty)
        #expect(opened.frame.size == CGSize(width: 900, height: 600))
    }

    @Test func cancellingAnOpenRequestLeavesNoWindowClaim() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let example = record(pane(remote, focus: true))
        let store = WorkspaceStore(directory: directory)
        let snapshot = try store.replace([example], reviewing: store.load())
        let coordinator = WorkspaceCoordinator()
        coordinator.install(snapshot)
        coordinator.finishStartup()
        var presented = 0
        coordinator.present = { _, _ in presented += 1 }
        coordinator.request(example.id)
        #expect(presented == 1 && coordinator.isOpening(example.id))
        coordinator.cancel(example.id)
        #expect(!coordinator.isOpening(example.id) && coordinator.owner(example.id) == nil)
        coordinator.request(example.id)
        #expect(presented == 2)
        #expect(example.tabs.count == 1 && example.size.width == frame.width)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func automaticLocalStartCoexistsWithThreeKeyboardCards() async throws {
        let left = WorkspaceLayout.split(
            vertical: false, position: 0.45, first: pane(.localDirectory("/tmp")), second: pane(preset))
        let right = WorkspaceLayout.split(
            vertical: false, position: 0.5, first: pane(remote, focus: true),
            second: pane(.manualRemote(fallbackDirectory: nil)))
        let example = record(.split(vertical: true, position: 0.5, first: left, second: right))
        let controller = open(example)
        defer { close(controller) }
        let split = try #require(controller.selectedTab?.split)
        let children = split.panesInLayoutOrder
        try #require(children.count == 4)
        let (local, custom, top, bottom) = (children[0], children[1], children[2], children[3])
        #expect(split.focusedPane === top)
        #expect(controller.window?.firstResponder === top.keyboardTarget)
        #expect(top.keyboardTarget === top.workspaceRecovery.card?.primary)
        #expect(top.workspaceLocation.contains("Publish"))
        #expect(top.workspaceLocation.contains(L10n.text("workspace.topRight")))
        #expect(bottom.workspaceLocation.contains(L10n.text("workspace.bottomRight")))
        #expect(top.workspaceLocation != bottom.workspaceLocation)
        #expect(top.workspaceRecovery.card?.accessibilityLabel()?.contains("/tmp") == true)
        #expect(bottom.workspaceRecovery.card?.accessibilityLabel()?.contains(NSHomeDirectory()) == true)
        #expect(custom.workspaceRecovery.card?.primary?.accessibilityIdentifier() == "workspace.preset")
        let token = top.workspaceRecovery.target()
        split.takeFocus(bottom)
        await waitUntil("just the local login shell") { local.session != nil }
        #expect(controller.window?.firstResponder === bottom.keyboardTarget)
        #expect(local.launchedCommand?.arguments == ["-l"])
        #expect(local.session?.pty.confirmedWorkingDirectory("/tmp") == "/tmp")
        #expect(children.dropFirst().allSatisfy { $0.session == nil && $0.preset == nil && $0.terminalView == nil })
        #expect(token.accepts(top) && !token.accepts(bottom))
        top.startWorkspaceShell(in: "/tmp")
        #expect(top.terminalView == nil)
        #expect(!token.accepts(top))
        await waitUntil("the explicit local choice") { top.session != nil }
        #expect(top.workspaceLocalOverride && top.pendingWorkspaceStart == nil)
        #expect(top.session?.pty.confirmedWorkingDirectory("/tmp") == "/tmp")
        #expect(split.focusedPane === bottom && controller.window?.firstResponder === bottom.keyboardTarget)
        let reopened = open(example)
        defer { close(reopened) }
        let next = try #require(reopened.selectedTab?.split.panesInLayoutOrder[2])
        #expect(next.session == nil && next.pendingWorkspaceStart == remote)
    }

    @Test func movedAndReopenedCardsDiscardStaleChoices() throws {
        let example = record(.split(vertical: true, position: 0.5,
                                    first: pane(preset, focus: true), second: pane(remote)))
        let controller = open(example)
        defer { close(controller) }
        let split = try #require(controller.selectedTab?.split)
        let card = try #require(split.focusedPane)
        let original = card.workspaceRecovery.target()
        let location = card.workspaceLocation
        split.swapPaneRight(nil)
        #expect(!original.accepts(card) && card.workspaceLocation != location)
        let choice = card.workspaceRecovery.target()
        var old = Preset(name: "removed-\(UUID())")
        old.shell = "/usr/bin/ssh"
        old.arguments = ["unused.invalid"]
        card.workspaceRecovery.confirm(old, target: choice)
        #expect(card.session == nil && card.preset == nil && card.pendingWorkspaceStart == preset)
        #expect(card.workspaceRecovery.card?.accessibilityLabel()?.contains(L10n.text("workspace.changed")) == true)
        let closing = card.workspaceRecovery.target()
        split.closePane(card)
        split.splitTransition.finish()
        #expect(!closing.accepts(card))
        split.reopenClosedPane(nil)
        let again = try #require(split.focusedPane)
        #expect(again !== card && again.pendingWorkspaceStart == preset)
        #expect(again.workspacePaneID == card.workspacePaneID && again.session == nil && again.terminalView == nil)
        #expect(!closing.accepts(again))
        #expect(again.keyboardTarget === again.workspaceRecovery.card?.primary)
        #expect(L10n.text("workspace.layoutChanged") != L10n.text("workspace.changed"))
        #expect(!L10n.text("workspace.layoutChanged").isEmpty)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement),
          arguments: [true, false], [EACCES, ENOENT, ETIMEDOUT])
    func failedChecksRetainTheExactIntent(root: Bool, code: Int32) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try PrivateFile.createDirectory(at: folder)
        #expect(PaneSpawn.directoryError(folder.path) == 0)
        try FileManager.default.removeItem(at: folder)
        let missing = WorkspacePaneStart.manualRemote(fallbackDirectory: folder.path)
        let leaf = pane(missing, focus: true)
        let tree = root ? leaf : WorkspaceLayout.split(
            vertical: true, position: 0.5, first: pane(.localDirectory("/tmp")),
            second: .split(vertical: false, position: 0.5, first: pane(preset), second: leaf))
        let controller = open(record(tree))
        defer { close(controller) }
        let split = try #require(controller.selectedTab?.split)
        let target = try #require(split.focusedPane)
        let realStart = target.workspaceRecovery.start
        target.workspaceRecovery.start = { size, path, _, _ in
            Result {
                () throws(PTYError) -> PaneSpawn.Started in
                try PaneSpawn.start(
                    size: size, directory: path, directoryChecked: code == ENOENT, scrollbackLimit: 10,
                    strictDirectory: true, probe: { _ in code },
                    beforeSpawn: { attempt in
                        #expect(code == ENOENT && attempt.directory == folder.path)
                    })
            }
        }
        target.startWorkspaceShell(in: folder.path)
        #expect(target.terminalView == nil)
        await waitUntil("retryable directory failure") { target.workspaceStartError != nil }
        #expect(target.workspaceStartError == .spawnFailed(code: code))
        let card = try #require(target.workspaceRecovery.card)
        #expect(card.accessibilityLabel()?.contains(folder.path) == true)
        #expect(card.primary?.accessibilityIdentifier() == "workspace.retry")
        #expect(target.pendingWorkspaceStart == missing && target.session == nil && target.terminalView == nil)
        if code == ETIMEDOUT {
            #expect(card.accessibilityLabel()?.contains(L10n.text("workspace.timeout")) == true)
            #expect(card.accessibilityLabel()?.contains(L10n.text("workspace.missing")) == false)
        }
        if !root {
            await waitUntil("the healthy sibling") { split.panesInLayoutOrder[0].isOperable }
            split.takeFocus(split.panesInLayoutOrder[0])
        }
        target.workspaceRecovery.start = realStart
        target.startWorkspaceShell(in: "/tmp")
        await waitUntil("the replacement directory") { target.session != nil }
        #expect(target.session?.pty.confirmedWorkingDirectory("/tmp") == "/tmp")
        #expect(target.pendingWorkspaceStart == nil && target.workspaceRecovery.card == nil)
        let holder = try #require(split.focusedPane)
        #expect((holder === target) == root)
        #expect(controller.window?.firstResponder === holder.keyboardTarget)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func cancellingALateChildAndFailedExactPresetKeepTheOriginalRequest() async throws {
        let example = record(pane(preset, focus: true))
        let controller = open(example)
        defer { close(controller) }
        let card = try #require(controller.selectedTab?.split.focusedPane)
        var broken = Preset(name: "broken")
        broken.shell = "/missing-\(UUID())"
        card.startWorkspacePreset(broken)
        await waitUntil("strict preset launch fails") { card.workspaceStartError != nil }
        #expect(card.pendingWorkspaceStart == preset && card.session == nil && card.preset == nil)
        let started = try PaneSpawn.start(
            size: .init(rows: 20, columns: 80), directory: "/tmp", scrollbackLimit: 100, strictDirectory: true)
        defer { started.discard() }
        var release: CheckedContinuation<Void, Never>?
        card.workspaceRecovery.start = { _, _, _, _ in
            await withCheckedContinuation { release = $0 }
            return .success(started)
        }
        card.startWorkspaceShell(in: "/tmp")
        await waitUntil("the spawn awaits completion") { release != nil }
        #expect(card.keyboardTarget === card.workspaceRecovery.card?.primary)
        #expect(card.terminalView == nil)
        let captured = try #require(controller.restorableStates.first?.layout.firstWorkspaceSlot)
        #expect(captured.pending == preset && !captured.startsLocalShell)
        card.workspaceRecovery.card?.primary?.performClick(nil)
        release?.resume()
        await waitUntil("late child is stopped") { started.session.pty.exitStatus != nil }
        #expect(card.pendingWorkspaceStart == preset && card.session == nil && card.preset == nil)
        #expect(card.workspaceRecovery.card?.primary?.accessibilityIdentifier() == "workspace.preset")
    }
}
