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
            Task { await refreshFromDisk() }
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
        let title = L10n.format("workspace.clearTitle", records.count)
        let alert = confirmation(title: title, detail: L10n.text("workspace.clearBody"), clear: true)
        let sorted = records.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let lines = sorted.reduce(0) { $0 + max(1, ($1.count + 29) / 30) }
        alert.accessoryView = WorkspaceAlert.list(
            sorted.joined(separator: "\n"), label: L10n.text("workspace.savedLayouts"),
            height: CGFloat(min(144, 16 * lines + 16)))
        confirm(.clear(Set(records.map(\.id))), alert: alert, using: coordinator, in: parent)
    }

    static func confirmation(title: String, detail: String, clear: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        let remove = alert.addButton(withTitle: L10n.text(clear ? "settings.action.clear" : "settings.action.remove"))
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.window.initialFirstResponder = cancel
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

    /// Rename one record only. External edits and stale revisions still
    /// go through the same comparison as the original operation.
    static func registerRename(
        id: UUID, expected: String, restore: String, in undo: UndoManager, using coordinator: WorkspaceCoordinator
    ) {
        undo.registerUndo(withTarget: coordinator) { [weak undo] owner in
            let pending = owner.renameQueue[id]
            guard let undo, (pending?.name ?? owner.snapshot[id]?.name) == expected else { return }
            registerRename(id: id, expected: restore, restore: expected, in: undo, using: owner)
            owner.suspendAutoSave()
            let token = UUID()
            let task = Task {
                defer {
                    owner.resumeAutoSave()
                    if owner.renameQueue[id]?.token == token { owner.renameQueue[id] = nil }
                }
                await pending?.task.value
                guard owner.snapshot[id]?.name == expected else { return }
                do {
                    try await owner.apply(.rename(id, restore), reviewing: owner.snapshot)
                } catch {
                    await owner.refreshFromDisk()
                    NSSound.beep()
                }
            }
            owner.renameQueue[id] = .init(token: token, name: restore, task: task)
        }
        undo.setActionName(L10n.text("workspace.renameAction"))
    }

    private static func commit(
        _ edit: WorkspaceCoordinator.Edit, previous: WorkspaceStore.Snapshot,
        using coordinator: WorkspaceCoordinator, in parent: NSWindow
    ) {
        Task { [weak parent] in
            defer { coordinator.resumeAutoSave() }
            do {
                try await coordinator.apply(edit, reviewing: previous)
                if case .rename(let id, _) = edit, let old = previous[id],
                    let next = coordinator.snapshot[id], let undo = parent?.undoManager {
                    registerRename(id: id, expected: next.name, restore: old.name, in: undo, using: coordinator)
                }
            } catch {
                let key: String
                switch error {
                case WorkspaceStore.Failure.duplicateName: key = "workspace.duplicateName"
                case WorkspaceStore.Failure.invalid: key = "workspace.invalidName"
                case WorkspaceStore.Failure.stale: key = "workspace.changed"
                default: key = "workspace.writeFailed"
                }
                if let parent, parent.isVisible {
                    let alert = NSAlert()
                    alert.messageText = L10n.text(key)
                    alert.present(for: parent) { _ in }
                }
                if key == "workspace.changed" { await coordinator.refreshFromDisk() }
            }
        }
    }
}
