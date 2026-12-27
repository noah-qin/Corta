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

    func flushAutoSave(
        for controller: TerminalWindowController, closing: Bool = false, completion: DispatchGroup? = nil
    ) {
        guard let id = controller.workspaceID else {
            attachBarrier(completion)
            return
        }
        if !closing, completion == nil, autoSaveSuspensionCount > 0 || controller.window?.attachedSheet != nil {
            deferredAutoSaves.insert(id)
            pendingAutoSaves.removeValue(forKey: id)?.cancel()
            return
        }
        pendingAutoSaves.removeValue(forKey: id)?.cancel()
        deferredAutoSaves.remove(id)
        guard owner(id) === controller, snapshot.isWritable, let previous = snapshot[id],
            !controller.tabs.isEmpty,
            let draft = WorkspaceLiveSync.capture(controller, previous: previous)
        else {
            attachBarrier(completion)
            return
        }
        // An earlier save may already have passed its last pre-rename check.
        // Even a return to the installed layout must follow it on the queue.
        guard draft.record != previous || writingAutoSaves[id] != nil else {
            stampIfNeeded(draft.capture, in: controller, record: previous)
            attachBarrier(completion)
            return
        }
        writeAutoSave(id: id, draft: draft, controller: controller, completion: completion)
    }

    func flushAllAutoSaves(into group: DispatchGroup? = nil) {
        for controller in openOwners {
            flushAutoSave(for: controller, completion: group)
        }
    }

    private func attachBarrier(_ group: DispatchGroup?) {
        if let group { WorkspaceStore.writeQueue.async(group: group) {} }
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
        controller: TerminalWindowController, completion: DispatchGroup?
    ) {
        let store = self.store
        let baseSnapshot = snapshot
        let record = draft.record
        let capture = draft.capture
        let save = AutoSave()
        writingAutoSaves.updateValue(save, forKey: id)?.supersede()
        WorkspaceStore.writeQueue.async(group: completion) { [weak self, weak controller] in
            guard save.isCurrent else { return }
            // updateRecord preserves the current name and skips identical bytes.
            let updated = try? store.updateRecord(id, apply: { _ in record }, shouldCommit: { save.isCurrent })
            DispatchQueue.main.async { [weak self, weak controller] in
                guard let self, self.writingAutoSaves[id] === save else { return }
                self.writingAutoSaves.removeValue(forKey: id)
                guard let updated else {
                    // A superseded write may have committed before this one failed.
                    Task { await self.refreshFromDisk() }
                    return
                }
                if updated != self.snapshot, !self.install(updated, replacing: baseSnapshot) {
                    Task { await self.refreshFromDisk() }
                }
                guard let controller, self.owner(id) === controller,
                    capture.stillMatches(controller), let saved = updated[id]
                else { return }
                capture.stamp(controller, record: saved)
                WorkspaceLiveSync.clearStaleMappedStarts(in: controller, record: saved)
            }
        }
    }
}
