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

extension WorkspaceCoordinator {
    enum Edit: Equatable {
        case create(Workspace)
        case rename(UUID, String)
        case remove(UUID)
        case clear(Set<UUID>)
    }

    /// Apply only the exact set the user reviewed. Never mutate owners,
    /// labels or the live count speculatively. A failed write is a no-op.
    func apply(_ edit: Edit, reviewing previous: WorkspaceStore.Snapshot) async throws {
        guard snapshot == previous else { throw WorkspaceStore.Failure.stale }
        var records = previous.records
        switch edit {
        case .create(let record):
            guard previous[record.id] == nil else { throw WorkspaceStore.Failure.stale }
            records.append(try record.checked())
        case let .rename(id, name):
            guard let index = records.firstIndex(where: { $0.id == id }) else { throw WorkspaceStore.Failure.stale }
            records[index].name = Workspace.normalizedName(name)
        case .remove(let id):
            guard previous[id] != nil else { throw WorkspaceStore.Failure.stale }
            records.removeAll { $0.id == id }
        case .clear(let ids):
            guard !ids.isEmpty, ids == Set(records.map(\.id)) else { throw WorkspaceStore.Failure.stale }
            records.removeAll()
        }
        let pending = records
        let store = self.store
        let mirror = snapshotMirror
        let next: WorkspaceStore.Snapshot = try await withCheckedThrowingContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                do {
                    let result = try store.replace(pending, reviewing: previous, shouldCommit: {
                        mirror.matches(previous)
                    })
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        if !install(next, replacing: previous) {
            await refreshFromDisk()
        }
        (NSApp.delegate as? AppDelegate)?.noteLayoutChanged()
    }

    /// An external change may invalidate a selection. A read error must
    /// never be interpreted as an instruction to detach every live window.
    func refreshFromDisk() async {
        let before = snapshot
        let store = self.store
        let latest = await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async { continuation.resume(returning: store.load()) }
        }
        if latest.isWritable, latest != before, snapshot == before { install(latest) }
    }
}

enum WorkspaceManagement {
    static func rename(_ row: WorkspaceItem, using coordinator: WorkspaceCoordinator, in parent: NSWindow) {
        guard coordinator.snapshot[row.id] == row.record else { NSSound.beep(); return }
        let previous = coordinator.snapshot
        let alert = NSAlert()
        alert.messageText = L10n.text("workspace.renameTitle")
        let field = NSTextField(string: row.record.name)
        field.font = .systemFont(ofSize: 13)
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.setAccessibilityLabel(L10n.text("workspace.name"))
        alert.accessoryView = WorkspaceFieldContainer(field)
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: L10n.text("workspace.rename"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        coordinator.suspendAutoSave()
        alert.present(for: parent) { [weak parent] response in
            guard response == .alertFirstButtonReturn, let parent else {
                coordinator.resumeAutoSave()
                return
            }
            let name = Workspace.normalizedName(field.stringValue)
            guard name != row.record.name else {
                coordinator.resumeAutoSave()
                return
            }
            commit(.rename(row.id, name), previous: previous, using: coordinator, in: parent)
        }
    }

    static func remove(_ row: WorkspaceItem, using coordinator: WorkspaceCoordinator, in parent: NSWindow) {
        guard coordinator.snapshot[row.id] == row.record else { NSSound.beep(); return }
        let message = L10n.format("workspace.removeTitle", WorkspaceAlert.inlineName(row.record.name))
        let alert = confirmation(title: message, detail: L10n.text("workspace.removeBody"), clear: false)
        WorkspaceAlert.showFullNameIfNeeded(row.record.name, in: alert)
        confirm(.remove(row.id), alert: alert, using: coordinator, in: parent)
    }

    static func clear(using coordinator: WorkspaceCoordinator, in parent: NSWindow) {
        let records = coordinator.snapshot.records
        guard !records.isEmpty else { return }
        let alert = clearConfirmation(names: records.map(\.name))
        confirm(.clear(Set(records.map(\.id))), alert: alert, using: coordinator, in: parent)
    }

    static func clearConfirmation(names: [String]) -> NSAlert {
        let title = names.count == 1
            ? L10n.text("workspace.clearSingleTitle")
            : L10n.format("workspace.clearTitle", names.count)
        let alert = confirmation(title: title, detail: L10n.text("workspace.clearBody"), clear: true)
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let lines = sorted.reduce(0) { $0 + max(1, ($1.count + 29) / 30) }
        alert.accessoryView = WorkspaceAlert.list(
            sorted.joined(separator: "\n"), label: L10n.text("workspace.savedLayouts"),
            height: CGFloat(min(144, 16 * lines + 16)))
        return alert
    }

    static func confirmation(title: String, detail: String, clear: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        let remove = alert.addButton(withTitle: L10n.text(clear ? "settings.action.clear" : "settings.action.remove"))
        remove.hasDestructiveAction = true
        alert.requireExplicitChoice(cancel: cancel)
        return alert
    }

    private static func confirm(
        _ edit: WorkspaceCoordinator.Edit, alert: NSAlert, using coordinator: WorkspaceCoordinator, in parent: NSWindow
    ) {
        let previous = coordinator.snapshot
        coordinator.suspendAutoSave()
        alert.present(for: parent) { [weak parent] response in
            guard response == .alertSecondButtonReturn, let parent else {
                coordinator.resumeAutoSave()
                return
            }
            commit(edit, previous: previous, using: coordinator, in: parent)
        }
    }

    static func registerRename(
        restoring old: Workspace, expected: String, in undo: UndoManager, using coordinator: WorkspaceCoordinator,
        onFailure: @escaping (String) -> Void
    ) {
        RenameAction(id: old.id, onFailure: onFailure)
            .register(expected: expected, restore: old.name, in: undo, using: coordinator)
    }

    /// UndoManager needs its inverse synchronously, before the disk result is
    /// known. Give each rename a distinct target so a failed write can withdraw
    /// just its own inverse, even if another edit has since entered the stack.
    private final class RenameAction {
        let id: UUID
        let onFailure: (String) -> Void
        private var requested: [UInt64: String] = [:]

        init(id: UUID, onFailure: @escaping (String) -> Void) {
            self.id = id
            self.onFailure = onFailure
        }

        func register(expected: String, restore: String, in undo: UndoManager, using owner: WorkspaceCoordinator) {
            // UndoManager holds its target weakly. The handler owns this action.
            undo.registerUndo(withTarget: self) { [self, weak undo, weak owner] _ in
                guard let undo, let owner else { return }
                let before = owner.snapshot
                let priorTask = owner.renameTasks[id]
                guard priorTask != nil || before[id]?.name == expected else {
                    onFailure(L10n.text("workspace.renameConflict"))
                    return
                }
                register(expected: restore, restore: expected, in: undo, using: owner)
                // Only coalesce adjacent requests. A different rename queued
                // in between still needs this action's intermediate name.
                if let tail = owner.renameTaskVersions[id], requested[tail] != nil {
                    requested[tail] = restore
                    return
                }
                owner.suspendAutoSave()
                let version = (owner.renameTaskVersions[id] ?? 0) &+ 1
                requested[version] = restore
                owner.renameTaskVersions[id] = version
                let chained = Task { @MainActor in
                    defer {
                        requested[version] = nil
                        owner.resumeAutoSave()
                        if owner.renameTaskVersions[id] == version {
                            owner.renameTasks.removeValue(forKey: id)
                            owner.renameTaskVersions.removeValue(forKey: id)
                        }
                    }
                    if let priorTask { await priorTask.value }
                    let current = owner.snapshot
                    guard current[id]?.name == expected else {
                        undo.removeAllActions(withTarget: self)
                        onFailure(L10n.text("workspace.renameConflict"))
                        return
                    }
                    await apply(restore, version: version, reviewing: current, in: undo, using: owner)
                }
                owner.renameTasks[id] = chained
            }
            undo.setActionName(L10n.text("workspace.rename"))
        }

        private func apply(
            _ name: String, version: UInt64, reviewing snapshot: WorkspaceStore.Snapshot,
            in undo: UndoManager, using owner: WorkspaceCoordinator
        ) async {
            do {
                var next = name
                var previous = snapshot
                while true {
                    try await owner.apply(.rename(id, next), reviewing: previous)
                    previous = owner.snapshot
                    guard previous[id]?.name == next else { throw WorkspaceStore.Failure.stale }
                    guard let target = requested[version], target != next else { return }
                    next = target
                }
            } catch {
                undo.removeAllActions(withTarget: self)
                await owner.refreshFromDisk()
                onFailure(WorkspaceManagement.failureMessage(error, undoingRename: true))
            }
        }
    }

    private static func failureMessage(_ error: Error, undoingRename: Bool = false) -> String {
        switch error {
        case WorkspaceStore.Failure.duplicateName: L10n.text("workspace.duplicateName")
        case WorkspaceStore.Failure.invalid: L10n.text("workspace.invalidName")
        case WorkspaceStore.Failure.tooLarge: L10n.text("workspace.cannotSave")
        case WorkspaceStore.Failure.stale: L10n.text(undoingRename ? "workspace.renameConflict" : "workspace.changed")
        default: L10n.text("workspace.writeFailed")
        }
    }

    private static func showFailure(_ message: String, in parent: NSWindow?) {
        guard let parent, parent.isVisible else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.present(for: parent) { _ in }
    }

    private static func commit(
        _ edit: WorkspaceCoordinator.Edit, previous: WorkspaceStore.Snapshot,
        using coordinator: WorkspaceCoordinator, in parent: NSWindow
    ) {
        Task { [weak parent] in
            defer { coordinator.resumeAutoSave() }
            do {
                try await coordinator.apply(edit, reviewing: previous)
                if case let .rename(id, name) = edit, let old = previous[id], let undo = parent?.undoManager {
                    guard coordinator.snapshot[id]?.name == name else { throw WorkspaceStore.Failure.stale }
                    registerRename(
                        restoring: old, expected: name, in: undo, using: coordinator
                    ) { [weak parent] message in
                        showFailure(message, in: parent)
                    }
                }
            } catch {
                if case WorkspaceStore.Failure.stale = error { await coordinator.refreshFromDisk() }
                showFailure(failureMessage(error), in: parent)
            }
        }
    }
}
