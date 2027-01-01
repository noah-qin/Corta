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

/// Builds an auto-save snapshot of a live workspace window while preserving
/// every explicit trust and recovery boundary: kernel-confirmed local paths
/// only, manual remote/preset slots without hosts or commands, and untouched
/// pending/offline cards or one-time local overrides.
@MainActor
enum WorkspaceLiveSync {
    struct SnapshotDraft {
        let capture: WorkspaceCapture
        let record: Workspace
    }

    static func capture(_ source: TerminalWindowController, previous: Workspace) -> SnapshotDraft? {
        guard source.workspaceID == previous.id, !source.tabs.isEmpty, source.window != nil,
            let capture = WorkspaceCapture(source, updating: previous)
        else { return nil }
        let previousPanes = Dictionary(uniqueKeysWithValues: previous.panes.map { ($0.id, $0) })
        var builtTabs: [WorkspaceTab] = []
        builtTabs.reserveCapacity(capture.tabs.count)
        for (tab, liveTab) in zip(capture.tabs, source.tabs) {
            let livePanes = liveTab.split.panesInLayoutOrder
            guard tab.panes.count == livePanes.count else { return nil }
            var index = 0
            let layout = tab.shape.resolve {
                let pane = tab.panes[index]
                let livePane = livePanes[index]
                index += 1
                let start = resolvedStart(
                    for: pane, livePane: livePane, saved: previousPanes[pane.id])
                return WorkspacePane(id: pane.id, isFocused: pane.focused, start: start)
            }
            builtTabs.append(WorkspaceTab(id: tab.id, customTitle: tab.customTitle, layout: layout))
        }
        guard let record = try? Workspace(
            id: previous.id, name: previous.name, size: capture.size,
            tabs: builtTabs, selectedTabIndex: capture.selected
        ).checked() else { return nil }
        return SnapshotDraft(capture: capture, record: record)
    }

    static func needsStamp(_ capture: WorkspaceCapture, in source: TerminalWindowController) -> Bool {
        guard source.tabs.count == capture.tabs.count else { return false }
        for (tab, liveTab) in zip(capture.tabs, source.tabs) {
            if liveTab.workspaceTabID != tab.id || liveTab.isWorkspaceImport { return true }
            let livePanes = liveTab.split.panesInLayoutOrder
            guard livePanes.count == tab.panes.count else { return false }
            for (pane, livePane) in zip(tab.panes, livePanes) {
                if livePane.workspacePaneID != pane.id || livePane.isWorkspaceImport { return true }
            }
        }
        return false
    }

    static func clearStaleMappedStarts(in source: TerminalWindowController, record: Workspace) {
        let mappedIDs = Set(record.panes.filter { $0.start.isMapped && $0.start.kind == .local }.map(\.id))
        for tab in source.tabs {
            for pane in tab.split.panes {
                if let id = pane.workspacePaneID, !mappedIDs.contains(id) {
                    pane.workspaceMappedStart = nil
                }
            }
        }
    }

    static func resolveStart(
        pending: WorkspacePaneStart?,
        origin: (localOverride: Bool, imported: Bool),
        isHandTypedRemote: Bool,
        proposal: WorkspaceCapture.Proposal,
        saved: WorkspacePane?
    ) -> WorkspacePaneStart {
        if let pending {
            if origin.imported, pending.kind.isManual {
                return pending.kind == .remote
                    ? .manualRemote(fallbackDirectory: nil)
                    : .manualPreset(fallbackDirectory: nil)
            }
            return pending
        }
        if origin.localOverride, let saved { return saved.start }
        // A hand-typed `ssh` inside a local shell stays transient so it never
        // wipes the pane's saved local project directory.
        if isHandTypedRemote, let saved, saved.start.kind == .local {
            return saved.start
        }
        if proposal.kind.isManual {
            let fallback = saved.flatMap { $0.start.kind == proposal.kind ? $0.start.directory : nil }
            return proposal.kind == .remote
                ? .manualRemote(fallbackDirectory: fallback)
                : .manualPreset(fallbackDirectory: fallback)
        }
        if let start = proposal.start { return start }
        if let saved { return saved.start }
        return .chooseDirectory
    }

    private static func resolvedStart(
        for pane: WorkspaceCapture.Pane, livePane: TerminalPaneViewController, saved: WorkspacePane?
    ) -> WorkspacePaneStart {
        resolveStart(
            pending: pane.pending,
            origin: (pane.localOverride, pane.imported),
            isHandTypedRemote: livePane.preset == nil && livePane.restorableRemote == .launcher,
            proposal: pane.proposal,
            saved: saved)
    }
}

extension WorkspaceCoordinator {
    func suspendAutoSave() {
        autoSaveSuspensionCount += 1
        for (id, item) in pendingAutoSaves {
            item.cancel()
            deferredAutoSaves.insert(id)
        }
        pendingAutoSaves.removeAll()
    }

    func resumeAutoSave() {
        guard autoSaveSuspensionCount > 0 else { return }
        autoSaveSuspensionCount -= 1
        guard autoSaveSuspensionCount == 0 else { return }
        let deferred = deferredAutoSaves
        deferredAutoSaves.removeAll()
        for id in deferred {
            if let controller = owner(id) {
                scheduleAutoSave(for: controller)
            }
        }
    }

    func scheduleAutoSave(for controller: TerminalWindowController) {
        guard !isStartingUp, let id = controller.workspaceID, owner(id) === controller,
            snapshot.isWritable, snapshot[id] != nil, !controller.tabs.isEmpty
        else { return }
        if autoSaveSuspensionCount > 0 || controller.window?.attachedSheet != nil {
            deferredAutoSaves.insert(id)
            pendingAutoSaves.removeValue(forKey: id)?.cancel()
            return
        }
        pendingAutoSaves.removeValue(forKey: id)?.cancel()
        let item = DispatchWorkItem { [weak self, weak controller] in
            guard let self else { return }
            self.pendingAutoSaves.removeValue(forKey: id)
            guard let controller else { return }
            self.flushAutoSave(for: controller)
        }
        pendingAutoSaves[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + autoSaveDelay, execute: item)
    }

    enum AutoSaveReason { case change, close, quit }

    @discardableResult
    func flushAutoSave(
        for controller: TerminalWindowController, reason: AutoSaveReason = .change, completion: DispatchGroup? = nil
    ) -> AutoSave? {
        guard let id = controller.workspaceID, owner(id) === controller else { return nil }
        pendingAutoSaves.removeValue(forKey: id)?.cancel()
        if reason == .change, autoSaveSuspensionCount > 0 || controller.window?.attachedSheet != nil {
            deferredAutoSaves.insert(id)
            return nil
        }
        deferredAutoSaves.remove(id)
        guard snapshot.isWritable, let previous = snapshot[id], !controller.tabs.isEmpty,
            let draft = WorkspaceLiveSync.capture(controller, previous: previous)
        else {
            if reason != .quit {
                let key = !snapshot.isWritable ? "workspace.readOnly" : "workspace.cannotSave"
                controller.window?.terminalSplit?.focusedPane?.terminalView?.showToast(
                    L10n.text(key), kind: .warning)
            }
            return nil
        }

        // An earlier save may already have passed its last pre-rename check.
        // Even a return to the installed layout must follow it on the queue.
        let unchanged = draft.record == previous && writingAutoSaves[id] == nil
        if unchanged, reason != .quit {
            stampIfNeeded(draft.capture, in: controller, record: previous)
            return nil
        }
        return writeAutoSave(id: id, draft: draft, controller: controller,
                             verifyOnly: unchanged, completion: completion)
    }

    func flushAllAutoSaves() -> WorkspaceQuitSave {
        // A window that just closed can still have a final write on the queue.
        let closing = writingAutoSaves.filter { owner($0.key) == nil }.map(\.value)
        let owners = openOwners
        let writes = owners.compactMap { flushAutoSave(for: $0, reason: .quit) }
        return WorkspaceQuitSave(
            requested: closing.count + owners.count,
            writes: closing + writes,
            ownerIDs: owners.compactMap(\.workspaceID),
            defaultFailureReason: !snapshot.isWritable ? .readOnly : .capacity)
    }

    private func stampIfNeeded(
        _ capture: WorkspaceCapture, in controller: TerminalWindowController, record: Workspace
    ) {
        guard WorkspaceLiveSync.needsStamp(capture, in: controller) else { return }
        capture.stamp(controller, record: record)
        WorkspaceLiveSync.clearStaleMappedStarts(in: controller, record: record)
    }

    private func writeAutoSave(
        id: UUID, draft: WorkspaceLiveSync.SnapshotDraft,
        controller: TerminalWindowController, verifyOnly: Bool, completion: DispatchGroup?
    ) -> AutoSave? {
        guard let baseline = layoutBaseline(for: id) else { return nil }
        let store = self.store
        let baseSnapshot = snapshot
        let record = draft.record
        let capture = draft.capture
        let save = AutoSave()
        writingAutoSaves.updateValue(save, forKey: id)?.supersede()
        save.finished.enter()
        WorkspaceStore.writeQueue.async(group: completion) { [weak self, weak controller] in
            defer { save.finished.leave() }
            guard save.isCurrent else { return }
            // An unchanged window must not overwrite an external edit. Check
            // the actual disk record under the same lock, accepting renames.
            let writeResult = Result {
                try store.updateRecord(
                    id, apply: { current in
                        guard !verifyOnly, baseline.matches(current) else { return nil }
                        return record
                    },
                    shouldCommit: { save.isCurrent })
            }
            let updated = (try? writeResult.get()) ?? nil
            var expected = record
            expected.name = updated?[id]?.name ?? record.name
            let didSave = updated?[id] == expected
            // Publish on the serial disk queue before a newer save can run.
            // Its predecessor may already have committed but not yet reached main.
            if didSave { baseline.saved(expected) }
            let failureReason = didSave ? nil : Self.classifyAutoSaveFailure(writeResult)
            save.complete(saved: didSave, reason: failureReason)
            DispatchQueue.main.async { [weak self, weak controller] in
                guard let self, self.writingAutoSaves[id] === save else { return }
                if !didSave, save.isCurrent, let controller, self.owner(id) === controller {
                    let messageKey = failureReason == .capacity ? "workspace.cannotSave" : "workspace.writeFailed"
                    controller.window?.terminalSplit?.focusedPane?.terminalView?.showToast(
                        L10n.text(messageKey), kind: .warning)
                }
                if let updated, updated == self.snapshot || self.install(updated, replacing: baseSnapshot) {
                    if self.writingAutoSaves[id] === save { self.writingAutoSaves.removeValue(forKey: id) }
                } else {
                    // Another workspace changed the base, or an earlier rename
                    // may have committed before this write failed. Keep the
                    // in-flight marker until memory has caught up.
                    Task {
                        await self.refreshFromDisk()
                        if self.writingAutoSaves[id] === save { self.writingAutoSaves.removeValue(forKey: id) }
                    }
                }
                guard let updated, save.state == .saved, let controller, self.owner(id) === controller,
                    capture.stillMatches(controller), let saved = updated[id]
                else { return }
                capture.stamp(controller, record: saved)
                WorkspaceLiveSync.clearStaleMappedStarts(in: controller, record: saved)
            }
        }
        return save
    }
    private nonisolated static func classifyAutoSaveFailure(
        _ result: Result<WorkspaceStore.Snapshot?, any Error>
    ) -> AutoSave.FailureReason {
        guard case .failure(let error) = result, let storeError = error as? WorkspaceStore.Failure else {
            return .writeFailed
        }
        switch storeError {
        case .tooLarge, .invalid: return .capacity
        case .unreadable: return .readOnly
        default: return .writeFailed
        }
    }
}

/// One deadline for all final snapshots. A review ahead of these writes can
/// synchronously consult the main actor, so only a background worker waits.
nonisolated struct WorkspaceQuitSave: Sendable {
    enum Outcome { case saved, failed, timedOut }

    let requested: Int
    let writes: [WorkspaceCoordinator.AutoSave]
    var ownerIDs: [UUID] = []
    var defaultFailureReason: WorkspaceCoordinator.AutoSave.FailureReason = .writeFailed

    var failureReason: WorkspaceCoordinator.AutoSave.FailureReason {
        writes.compactMap(\.failureReason).first ?? defaultFailureReason
    }

    func result(until deadline: DispatchTime) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: wait(until: deadline))
            }
        }
    }

    func wait(until deadline: DispatchTime) -> Outcome {
        for write in writes where write.finished.wait(timeout: deadline) == .timedOut {
            return .timedOut
        }
        guard requested == writes.count, writes.allSatisfy({ $0.state == .saved }) else { return .failed }
        return .saved
    }
}
