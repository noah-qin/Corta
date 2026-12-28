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
import Observation
import Synchronization

/// The same table powers a temporary window, a new closed layout and
/// maintenance of an existing layout. No mode reads a running pane.
@MainActor
@Observable
final class WorkspaceMappingReview {
    private nonisolated final class StateBox: Sendable {
        struct Value: Sendable {
            var generation = UUID()
            var cancelled = false
        }
        private let state = Mutex(Value())
        var generation: UUID { state.withLock { $0.generation } }
        func nextGeneration() -> UUID {
            state.withLock {
                let id = UUID()
                $0.generation = id
                return id
            }
        }
        func setCancelled(_ cancelled: Bool) { state.withLock { $0.cancelled = cancelled } }
        func isValid(token: UUID) -> Bool { state.withLock { $0.generation == token && !$0.cancelled } }
    }

    let coordinator: WorkspaceCoordinator
    let library: WorkspaceStore.Snapshot
    let saved: Workspace
    let relocating: Bool
    var saveCopy = false
    var name = ""
    var source = "" { didSet { if source != oldValue { invalidate() } } }
    var target = "" { didSet { if target != oldValue { invalidate() } } }
    private(set) var mapping: WorkspaceMapping?
    private(set) var checking = false
    private(set) var submitting = false
    private(set) var cancelled = false {
        didSet { stateBox.setCancelled(cancelled) }
    }
    private(set) var stale = false
    private(set) var problem: String?
    private var generation = UUID()
    @ObservationIgnored private nonisolated let stateBox = StateBox()

    init?(_ record: Workspace, coordinator: WorkspaceCoordinator, relocating: Bool) {
        let library = coordinator.snapshot
        guard library[record.id] == record, !record.startPaths.isEmpty, library.isWritable else { return nil }
        self.coordinator = coordinator
        self.saved = record
        self.library = library
        self.relocating = relocating
    }

    func suggestedFolder() async -> String? {
        let path = source
        guard saved.panes.contains(where: { $0.start.kind == .local && $0.start.directory == path }) else {
            return nil
        }
        let store = coordinator.store
        let suggested = await Task.detached(priority: .utility) { store.movedFolder(for: path) }.value
        return !cancelled && !Task.isCancelled && path == source ? suggested : nil
    }

    var temporary: Bool { !relocating && !saveCopy }
    var busy: Bool { checking || submitting }
    var canCheck: Bool {
        !cancelled && !stale && !busy && !source.isEmpty && !target.isEmpty
    }
    var nameError: String? {
        guard saveCopy && !relocating else { return nil }
        let label = Workspace.normalizedName(name)
        guard !label.isEmpty, Workspace.isPlainText(label), label.utf8.count <= 512
        else { return L10n.text("workspace.invalidName") }
        return library.nameAvailable(label) ? nil : L10n.text("workspace.duplicateName")
    }
    var canSubmit: Bool {
        !cancelled && !stale && !busy && nameError == nil && mapping?.rows.allSatisfy(\.isReady) == true
    }

    func cancel() {
        guard !submitting else { return }
        cancelled = true
        invalidate()
    }

    private func invalidate() {
        generation = stateBox.nextGeneration()
        checking = false
        problem = nil
        mapping = nil
    }

    /// This bounds the whole scan. A disconnected volume may still occupy
    /// one of PathProbe's limited workers, never the main actor.
    private nonisolated static func bounded<T: Sendable>(
        _ body: @escaping @Sendable () throws -> T
    ) throws -> T {
        let result = PathProbe.answer(timeout: .seconds(3)) { Result { try body() } }
        guard let result else { throw WorkspaceMapping.Problem.timedOut }
        return try result.get()
    }

    func preview() async {
        guard canCheck else { return }
        invalidate()
        let token = generation
        checking = true
        let saved = self.saved
        let source = self.source
        let target = self.target
        let result: Result<WorkspaceMapping, Error> = await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                continuation.resume(returning: Result {
                    try Self.bounded { try WorkspaceMapping.inspect(saved, from: source, to: target) }
                })
            }
        }
        guard token == generation else { return }
        checking = false
        do {
            mapping = try result.get()
        } catch { explain(error) }
    }

    func choose(_ choice: WorkspaceMapping.Choice, for id: String) {
        guard !busy, !cancelled,
            let index = mapping?.rows.firstIndex(where: { $0.id == id }) else { return }
        mapping?.rows[index].choice = choice
        problem = nil
    }

    /// Only fill undecided rows. Nothing is opened or written until the normal
    /// confirmation revalidates the other destinations.
    func deferRemaining() {
        guard !busy, !cancelled, !stale, var preview = mapping else { return }
        for index in preview.rows.indices where preview.rows[index].choice == nil {
            preview.rows[index].choice = .pending
        }
        mapping = preview
        problem = nil
    }

    func replace(_ id: String, with path: String) async {
        guard !busy, !cancelled, mapping?.rows.contains(where: { $0.id == id }) == true else { return }
        let token = generation
        checking = true
        let result: Result<WorkspaceMapping.Folder, Error> = await withCheckedContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                continuation.resume(returning: Result {
                    try Self.bounded {
                        guard let folder = WorkspaceMapping.Folder.resolve(path) else {
                            throw WorkspaceMapping.Problem.unavailableTarget
                        }
                        return folder
                    }
                })
            }
        }
        guard token == generation else { return }
        checking = false
        do {
            choose(.replacement(path, try result.get()), for: id)
        } catch { explain(error) }
    }

    /// The caller presents the window only after a successful temporary
    /// result. A save or relocation creates no window and moves no tab.
    @discardableResult
    func commit() async throws -> Workspace {
        guard !cancelled, !busy, let mapping, canSubmit else { throw WorkspaceMapping.Problem.incomplete }
        guard coordinator.snapshot == library else { throw WorkspaceStore.Failure.stale }
        submitting = true
        problem = nil
        defer { submitting = false }
        let store = coordinator.store
        let copyName = saveCopy && !relocating ? name : nil
        let transient = temporary
        let token = generation
        let library = self.library
        let proposed: Workspace = try await withCheckedThrowingContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                do {
                    guard store.load() == library else { throw WorkspaceStore.Failure.stale }
                    let result = try Self.bounded { try mapping.result(temporary: transient, newName: copyName) }
                    // A change during a slow scan must block a temporary launch
                    // just as the writer's final revision check would block a save.
                    if transient, store.load() != library { throw WorkspaceStore.Failure.stale }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        guard generation == token, !Task.isCancelled, coordinator.snapshot == library else {
            throw WorkspaceStore.Failure.stale
        }
        if transient { return proposed }

        let pending = library.records.filter { $0.id != proposed.id } + [proposed]
        let records = relocating ? library.records.map { $0.id == proposed.id ? proposed : $0 } : pending
        let stateBox = self.stateBox
        let mirror = coordinator.snapshotMirror
        let needsReverify = mapping.rows.contains { $0.choice != .pending }
        let next: WorkspaceStore.Snapshot = try await withCheckedThrowingContinuation { continuation in
            WorkspaceStore.writeQueue.async {
                do {
                    let result = try store.replace(records, reviewing: library, shouldCommit: {
                        if needsReverify,
                            (try? Self.bounded({ try mapping.verifiedChoices(temporary: false) })) == nil {
                            return false
                        }
                        return stateBox.isValid(token: token) && mirror.matches(library)
                    })
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        install(next, replacing: library, proposed: proposed)
        return proposed
    }

    private func install(
        _ next: WorkspaceStore.Snapshot, replacing library: WorkspaceStore.Snapshot, proposed: Workspace
    ) {
        if !coordinator.install(next, replacing: library) {
            Task { await coordinator.refreshFromDisk() }
        } else if relocating, let live = coordinator.owner(proposed.id) {
            // Detach the running window so its old shells cannot overwrite
            // the newly relocated start directories via auto-save.
            coordinator.detach(live)
        }
    }

    func explain(_ error: Error) {
        switch error {
        case WorkspaceMapping.Problem.invalidRoot:
            problem = L10n.text("workspace.needRoots")
        case WorkspaceMapping.Problem.unavailableTarget:
            problem = L10n.text("workspace.unavailableTarget")
        case WorkspaceMapping.Problem.timedOut:
            problem = L10n.text("workspace.timeout")
        case WorkspaceMapping.Problem.incomplete:
            problem = L10n.text("workspace.reviewMappings")
        case WorkspaceMapping.Problem.cannotFit:
            problem = L10n.text("workspace.largeTitle")
        case WorkspaceStore.Failure.stale:
            invalidate()
            stale = true
            problem = L10n.text("workspace.mapChanged")
        case WorkspaceMapping.Problem.changed:
            invalidate()
            problem = L10n.text("workspace.directoryChangedAgain")
        case WorkspaceStore.Failure.tooLarge, WorkspaceStore.Failure.invalid:
            problem = L10n.text("workspace.cannotSave")
        default:
            problem = L10n.text("workspace.writeFailed")
        }
    }
}

extension AppDelegate {
    /// Only the in-memory projection may launch. An unresolved pane stays
    /// manual when this ordinary, unbound window is restored at quit.
    @discardableResult
    func openTemporaryLayout(_ layout: Workspace, on screen: NSScreen) throws -> TerminalWindowController {
        let geometry = WorkspaceGeometry(layout, on: screen)
        guard geometry.problems.isEmpty else { throw WorkspaceMapping.Problem.cannotFit }
        let states = layout.manualStates(frame: geometry.frame)
        // A template not in this library cannot claim an ID. The resolver
        // clears all correspondence while preserving the launch intents.
        let ordinary = WorkspaceRestore.resolve([states], in: .init(), live: []).first?.states ?? []
        guard let first = ordinary.first else { throw WorkspaceMapping.Problem.incomplete }
        let controller = makeWindowController(setup: .init(restore: first, deferRestoredShellSpawn: true))
        controller.restoreTabs(ordinary.dropFirst(), selectedIndex: layout.selectedTabIndex)
        controller.window?.setFrame(geometry.frame, display: false)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        noteLayoutChanged()
        return controller
    }
}
