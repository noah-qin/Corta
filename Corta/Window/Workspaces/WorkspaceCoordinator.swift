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
import Synchronization

/// All entrances share this one claim table. The startup barrier covers
/// window construction and registration, not just the directory probes.
@MainActor
final class WorkspaceCoordinator {
    static let didChange = Notification.Name("Corta.workspaceDidChange")

    struct Request: Equatable {
        let id: UUID
        fileprivate let generation = UUID()
    }

    private struct Owner {
        weak var controller: TerminalWindowController?
        let baseline: LayoutBaseline
    }

    /// A library refresh does not update a live window. Only its own successful
    /// writes advance the layout it can safely replace, even after a refresh.
    nonisolated final class LayoutBaseline: Sendable {
        private let value: Mutex<Workspace?>

        init(_ record: Workspace?) { value = Mutex(record) }

        func matches(_ current: Workspace) -> Bool {
            value.withLock { original in
                var expected = original
                // A workspace rename is independent of edits inside its window.
                expected?.name = current.name
                return expected == current
            }
        }

        func saved(_ record: Workspace) { value.withLock { $0 = record } }
    }

    func layoutBaseline(for id: UUID) -> LayoutBaseline? { owners[id]?.baseline }

    nonisolated final class SnapshotMirror: Sendable {
        private let value = Mutex<WorkspaceStore.Snapshot>(WorkspaceStore.Snapshot())
        func set(_ snapshot: WorkspaceStore.Snapshot) { value.withLock { $0 = snapshot } }
        func matches(_ expected: WorkspaceStore.Snapshot) -> Bool { value.withLock { $0 == expected } }
    }

    /// Remains current through the main-queue callback, even after detach.
    nonisolated final class AutoSave: Sendable {
        enum State { case queued, saved, failed, superseded }
        enum FailureReason: Equatable, Sendable { case capacity, readOnly, writeFailed }

        let finished = DispatchGroup()
        private let status = Mutex(State.queued)
        private let failure = Mutex<FailureReason?>(nil)
        var state: State { status.withLock { $0 } }
        var failureReason: FailureReason? { failure.withLock { $0 } }
        var isCurrent: Bool { state != .superseded }

        func supersede() { status.withLock { $0 = .superseded } }

        func complete(saved: Bool, reason: FailureReason? = nil) {
            status.withLock {
                if $0 == .queued {
                    $0 = saved ? .saved : .failed
                    failure.withLock { $0 = saved ? nil : (reason ?? .writeFailed) }
                }
            }
        }
    }

    let store: WorkspaceStore
    private(set) var snapshot = WorkspaceStore.Snapshot()
    nonisolated let snapshotMirror = SnapshotMirror()
    private(set) var isStartingUp = true
    var autoSaveDelay: TimeInterval = 0.5
    private var queued: [UUID] = []
    private var opening: [UUID: Request] = [:]
    private var owners: [UUID: Owner] = [:]
    var openOwners: [TerminalWindowController] { owners.values.compactMap(\.controller) }
    var pendingAutoSaves: [UUID: DispatchWorkItem] = [:]
    var writingAutoSaves: [UUID: AutoSave] = [:]
    var autoSaveSuspensionCount = 0
    var deferredAutoSaves: Set<UUID> = []
    var renameTasks: [UUID: Task<Void, Never>] = [:]
    var renameTaskVersions: [UUID: UInt64] = [:]
    private(set) var recent: [UUID] = []

    /// A presenter can await a user choice. It must check isCurrent before
    /// constructing anything and finish the request on every exit.
    var present: ((Workspace, Request) -> Void)?
    var didInstall: ((Bool) -> Void)?

    init(store: WorkspaceStore = WorkspaceStore()) { self.store = store }

    func owner(_ id: UUID) -> TerminalWindowController? {
        guard let controller = owners[id]?.controller, controller.workspaceID == id else { return nil }
        return controller
    }

    /// Bind needs a readable record. An unread store still has to keep the
    /// restored claim so the next save does not erase it.
    func keepUnverifiedClaim(_ id: UUID, on controller: TerminalWindowController) {
        guard !snapshot.canRejectMissingClaims, snapshot[id] == nil else { return }
        owners[id] = Owner(controller: controller, baseline: LayoutBaseline(snapshot[id]))
        controller.workspaceCoordinator = self
        controller.workspaceID = id
        if controller.window?.isKeyWindow == true { activate(controller) }
    }

    func isOpening(_ id: UUID) -> Bool { opening[id] != nil || queued.contains(id) }

    func reload(_ store: WorkspaceStore = WorkspaceStore()) {
        install(store.load())
    }

    func install(_ updated: WorkspaceStore.Snapshot) {
        snapshot = updated
        snapshotMirror.set(updated)
        for id in Array(opening.keys) where updated[id] == nil { cancel(id) }
        if updated.canRejectMissingClaims {
            for id in Array(owners.keys) where updated[id] == nil {
                if let controller = owner(id) { detach(controller) }
            }
        }
        didInstall?(!updated.records.isEmpty)
        for entry in owners.values { entry.controller?.refreshWorkspaceCards() }
        AgentDirectory.breadcrumbsChanged()
        changed()
    }

    @discardableResult
    func install(_ updated: WorkspaceStore.Snapshot, replacing previous: WorkspaceStore.Snapshot) -> Bool {
        guard snapshot == previous else { return false }
        install(updated)
        return true
    }

    func finishStartup() {
        guard isStartingUp else { return }
        isStartingUp = false
        let pending = queued
        queued.removeAll()
        for id in pending { request(id) }
        changed()
    }

    func request(_ id: UUID) {
        if isStartingUp {
            if !queued.contains(id) { queued.append(id) }
            return
        }
        if let controller = owner(id) {
            focus(controller)
            return
        }
        guard opening[id] == nil, let record = snapshot[id], let present else { return }
        let request = Request(id: id)
        opening[id] = request
        changed()
        present(record, request)
    }

    func isCurrent(_ request: Request) -> Bool {
        opening[request.id] == request && owner(request.id) == nil && snapshot[request.id] != nil
    }

    @discardableResult
    func complete(_ request: Request, with controller: TerminalWindowController?) -> Bool {
        guard opening[request.id] == request else { return false }
        opening.removeValue(forKey: request.id)
        guard let controller, bind(request.id, to: controller) else {
            changed()
            return false
        }
        return true
    }

    func cancel(_ id: UUID) {
        opening.removeValue(forKey: id)
        queued.removeAll { $0 == id }
        changed()
    }

    /// Only a confirmed write or a verified restoration can transfer a
    /// binding. A second claimant never evicts a live owner.
    @discardableResult
    func bind(_ id: UUID, to controller: TerminalWindowController) -> Bool {
        guard snapshot[id] != nil, opening[id] == nil,
            owner(id) == nil || owner(id) === controller else { return false }
        if let previous = controller.workspaceID, previous != id { detach(controller) }
        owners[id] = Owner(controller: controller, baseline: LayoutBaseline(snapshot[id]))
        controller.workspaceCoordinator = self
        controller.workspaceID = id
        controller.updateWorkspaceToolbar(hasRecords: true)
        controller.refreshWorkspaceCards()
        AgentDirectory.breadcrumbsChanged()
        if controller.window?.isKeyWindow == true { activate(controller) }
        changed()
        return true
    }

    func detach(_ controller: TerminalWindowController) {
        guard let id = controller.workspaceID else { return }
        pendingAutoSaves.removeValue(forKey: id)?.cancel()
        deferredAutoSaves.remove(id)
        if owner(id) === controller {
            owners.removeValue(forKey: id)
            recent.removeAll { $0 == id }
        }
        controller.workspaceID = nil
        controller.workspaceCoordinator = nil
        for tab in controller.tabs { tab.clearWorkspaceIdentity() }
        controller.updateWorkspaceToolbar(hasRecords: !snapshot.records.isEmpty)
        controller.refreshWorkspaceCards()
        AgentDirectory.breadcrumbsChanged()
        changed()
    }

    func activate(_ controller: TerminalWindowController) {
        guard let id = controller.workspaceID, owner(id) === controller, recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        changed()
    }

    func previous(from controller: TerminalWindowController?) -> UUID? {
        recent.first { id in
            guard let target = owner(id), target !== controller else { return false }
            return !target.isConfirmingWorkspaceClose
        }
    }

    /// Previous Workspace must never cold-open a layout that closed after
    /// the history lookup. Focusing is the whole action.
    @discardableResult
    func focusOpen(_ id: UUID) -> Bool {
        guard let controller = owner(id) else { return false }
        focus(controller)
        return true
    }

    private func focus(_ controller: TerminalWindowController) {
        guard let window = controller.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKeyAndOrderFront(nil)
    }

    func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

extension TerminalTab {
    /// Live processes and pending choices belong to the tab, independently
    /// of which saved workspace (if any) can identify its panes.
    func clearWorkspaceIdentity(imported: Bool = false) {
        workspaceTabID = nil
        isWorkspaceImport = imported
        split.lastClosedPane?.workspacePaneID = nil
        for pane in split.panes {
            if imported { pane.invalidateWorkspaceChoice() }
            pane.workspacePaneID = nil
            pane.workspaceLocalOverride = false
            pane.workspaceMappedStart = nil
            pane.isWorkspaceImport = imported
        }
    }
}
