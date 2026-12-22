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

extension WorkspaceReviewTests {
    @Test func currentFolderShortcutOnlyOffersVerifiedNewLocalStarts() {
        let live = ObjectIdentifier(self.coordinator)
        func row(_ start: WorkspacePaneStart, imported: Bool = false, prior: UUID? = nil,
                 fallback: Bool = false, pending: Bool = false) -> WorkspaceReview.Row {
            let pane = WorkspaceCapture.Pane(
                id: UUID(), live: live, session: live, priorID: prior, imported: imported,
                localOverride: fallback, pending: pending ? start : nil, proposal: .init(start), focused: true)
            let place = WorkspaceReview.Place(tabID: UUID(), index: 0, title: "Debug", ordinal: 0, frame: .zero)
            return WorkspaceReview.Row(pane: pane, place: place, previous: nil, updating: true)
        }
        let local = WorkspacePaneStart.localDirectory("/tmp")
        var candidate = row(local)
        candidate.check([])
        #expect(!candidate.canUseCurrent)
        candidate.check(["/tmp"])
        #expect(candidate.canUseCurrent && candidate.needsConfirmation && candidate.choice == nil)
        candidate.select(local)
        #expect(!candidate.canUseCurrent && !candidate.needsConfirmation)
        candidate.check([])
        #expect(candidate.needsConfirmation && !candidate.canUseCurrent)
        for var other in [row(local, imported: true), row(local, prior: UUID()), row(local, fallback: true),
                          row(local, pending: true),
                          row(.manualRemote(fallbackDirectory: "/tmp")), row(.manualPreset(fallbackDirectory: nil))] {
            other.check(["/tmp"])
            #expect(!other.canUseCurrent && other.needsConfirmation)
        }
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func importedChoicesRemovedTabsAndAmbiguousIDs() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let saved = try await save(source)
        let former = source.tabs[1]
        source.closeTab(former)
        let first = WorkspaceSlot(id: UUID(), pending: .manualRemote(fallbackDirectory: root.path))
        let second = WorkspaceSlot(id: UUID(), pending: .manualPreset(fallbackDirectory: nil))
        let stage = WindowState(
            frame: .init(frame),
            layout: .split(
                vertical: true, position: 0.5, first: .pane(directory: nil, isFocused: true, workspace: first),
                second: .pane(directory: nil, workspace: second)))
        let imported = open([stage])
        defer { close(imported) }
        let transferred = try #require(imported.releaseAllTabs().first)
        source.receive(transferred)
        let form = try await review(source, .update)
        #expect(form.removedTabs.map(\.id) == [saved.tabs[1].id])
        #expect(form.removed.map(\.id) == [saved.panes[3].id])
        #expect(form.remaining == 2 && form.capture.tabs.last?.imported == true)
        #expect(form.rows.suffix(2).allSatisfy { $0.pane.imported && $0.current.directory == nil })
        #expect(form.rows[3].id != first.id && form.rows[4].id != second.id)
        form.rows[3].select(.manualRemote(fallbackDirectory: nil))
        form.rows[4].select(.manualPreset(fallbackDirectory: nil))
        let updated = try await form.commit(to: store)
        #expect(updated.panes[3].start == .manualRemote(fallbackDirectory: nil))
        #expect(updated.panes[4].start == .manualPreset(fallbackDirectory: nil))
        #expect(transferred.split.panes.allSatisfy { !$0.isWorkspaceImport && $0.session == nil })
        let children = source.tabs[0].split.panesInLayoutOrder
        children[0].workspacePaneID = children[1].workspacePaneID
        let uncertain = try await review(source, .update)
        #expect(uncertain.rows[0].saved == nil && uncertain.rows[1].saved == nil)
        #expect(uncertain.rows[0].id != uncertain.rows[1].id)
        #expect(uncertain.remaining == 2 && uncertain.removed.count == 2)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func unavailableNewPathKeepsChoicesAndOnlySavedPathsCanStayOffline() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        let saved = try await save(source)
        let form = try await review(source, .update)
        let temporary = folder("build")
        form.useFolder(temporary, row: 1, kind: .local)
        try FileManager.default.removeItem(atPath: temporary)
        await #expect(throws: WorkspaceReview.Problem.unavailable) { try await form.commit(to: store) }
        #expect(form.rows[1].unavailable == temporary && !form.canSave)
        #expect(form.rows[1].choice == .localDirectory(temporary))
        #expect(store.load()[saved.id] == saved)
        form.rows[1].select(.localDirectory(temporary), offline: true)
        #expect(!form.rows[1].keepOffline)
        form.rows[1].select(try #require(form.rows[1].saved))
        let previous = try #require(form.rows[3].saved)
        let docs = folder("Docs")
        try FileManager.default.moveItem(atPath: docs, toPath: folder("Detached"))
        await form.checkDirectories()
        #expect(form.rows[3].unavailable == docs && form.rows[3].needsConfirmation)
        form.rows[3].select(previous, offline: true)
        #expect(form.canSave && form.rows[3].keepOffline)
        let updated = try await form.commit(to: store)
        #expect(updated.panes[3].start == .localDirectory(docs))
        #expect(source.tabs[1].split.focusedPane?.session != nil)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func oneTimeLocalAlternativeKeepsTheManualTypeAfterQuit() async throws {
        try prepare()
        defer { clean() }
        let start = WorkspacePaneStart.manualRemote(fallbackDirectory: root.path)
        let slot = WorkspaceSlot(pending: start)
        let state = WindowState(frame: .init(frame), layout: .pane(directory: nil, isFocused: true, workspace: slot))
        let source = open([state])
        var closedSource = false
        defer { if !closedSource { close(source) } }
        let saved = try await save(source)
        let pane = try #require(source.selectedTab?.split.focusedPane)
        pane.startWorkspaceShell(in: root.path)
        await waitUntil("local alternative session") { pane.isOperable }
        let first = try await review(source, .update)
        #expect(first.rows.first?.choice == start && first.remaining == 0)
        let archive = SessionRestore(directory: root, storesSSHDestinations: false)
        archive.save(source.restorableStates)
        close(source)
        closedSource = true
        let relaunch = WorkspaceRestore.resolve([archive.load()], in: store.load(), live: [])
        let group = try #require(relaunch.first)
        let restored = open(group.states, workspace: group.workspaceID)
        defer { close(restored) }
        await waitUntil("live shell restored") { restored.selectedTab?.split.focusedPane?.isOperable == true }
        let second = try await review(restored, .update)
        #expect(second.rows[0].pane.localOverride && second.rows[0].typeChanged)
        #expect(second.rows[0].current.kind == .local && second.rows[0].choice == start)
        let confirmed = try await second.commit(to: store)
        #expect(confirmed.id == saved.id && confirmed.panes[0].start == start)
        #expect(confirmed.manualStates(frame: frame).first?.layout.firstWorkspaceSlot?.pending == start)
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func onlyUserTitlesAndLaunchKindsSurvive() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        source.tabs[0].customTitle = nil
        let children = source.tabs[0].split.panesInLayoutOrder
        let host = try #require(SSHTarget(key: "fixture@private.invalid:2222"))
        children[0].preset = SSHDestination.preset(for: host)
        var preset = Preset(name: "sensitive-preset")
        preset.shell = "/usr/bin/ssh"
        preset.arguments = ["other.invalid"]
        preset.environment = ["HIDDEN": "environment-marker"]
        children[1].preset = preset
        _ = children[2].session?.write(Array("printf '\\033]0;forged-title\\007'\n".utf8))
        let saved = try await save(source)
        #expect(saved.tabs[0].customTitle == nil && saved.tabs[1].customTitle == "Docs")
        #expect(saved.panes.map(\.start.kind) == [.remote, .preset, .local, .local])
        #expect(saved.panes.prefix(2).allSatisfy { $0.start.directory == nil })
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for token in ["private.invalid", "sensitive-preset", "other.invalid", "/usr/bin/ssh",
                      "environment-marker", "HIDDEN", "forged-title"] {
            #expect(!text.contains(token))
        }
        children[0].preset = nil
        let changed = try await review(source, .update)
        #expect(changed.rows[0].needsConfirmation && changed.rows[0].typeChanged)
    }

    @Test func unknownDirectoriesAndUntrustedPathsHaveNoDefault() {
        for path in [nil, "relative", "/tmp/a\nb", "/tmp/a\u{202E}b"] as [String?] {
            let proposal = WorkspaceCapture.Proposal(local: path)
            #expect(proposal.kind == .local && proposal.start == nil)
        }
    }

    @Test func diagramFramesPutTheFirstRowPaneOnTop() {
        let rows = WorkspaceShape.split(false, 0.5, .leaf, .leaf)
        let frames = rows.frames(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(frames.count == 2)
        #expect(frames[0].minY == 0 && frames[1].minY == 50)
        let columns = WorkspaceShape.split(true, 0.5, .leaf, .leaf)
        let sides = columns.frames(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(sides[0].minX == 0 && sides[1].minX == 50)
    }
}
