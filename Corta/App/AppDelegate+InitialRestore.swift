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

import Cocoa
import Synchronization
import UserNotifications

// MARK: - Restoring the arrangement

extension AppDelegate {

    /// The saved arrangement, or one window; restored windows are born in
    /// their saved directories, so no first window is opened to replace. The
    /// directories are checked off the main thread first: one on a mount that
    /// stopped answering held the whole launch. Local ones answer before the
    /// next pass of the run loop.
    func openInitialWindows() {
        configureWorkspaceOpen()
        isWaitingForRestore = true
        guard ConfigurationStore.shared.hasResolvedConfiguration else {
            openWindowsWithoutResolvedConfiguration()
            return
        }
        guard Self.isRestoreEnabled else {
            isWaitingForRestore = false
            if !launchedForFolder { openWindow(workingDirectory: nil) }
            finishOpeningInitialWindows(finishingWorkspaceStartup: false)
            loadWorkspacesInBackground()
            return
        }
        // Manual layouts are available even with automatic restore off.
        // Load both state files concurrently off the main thread.
        let templates = workspaces.store
        let store = SessionRestore.standard
        let group = DispatchGroup()
        let results = Mutex<(WorkspaceStore.Snapshot, SessionRestore.RestoreDecision?)>((.failed(.timeout), nil))
        group.enter()
        PathProbe.run {
            let snapshot =
                PathProbe.answer(timeout: SessionRestore.directoryCheckTimeout) {
                    templates.load()
                } ?? .failed(.timeout)
            results.withLock { $0.0 = snapshot }
            group.leave()
        }
        group.enter()
        PathProbe.run {
            let decision = PathProbe.answer(timeout: SessionRestore.directoryCheckTimeout) {
                try? store.readRestoreDecision()
            } ?? nil
            results.withLock { $0.1 = decision }
            group.leave()
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let (snapshot, decision) = results.withLock { $0 }
            self.workspaces.install(snapshot)
            self.finishInitialRestore(decision, store: store)
        }
    }

    private func openWindowsWithoutResolvedConfiguration() {
        layoutPersistenceSuspended = true
        isWaitingForRestore = false
        if !launchedForFolder { openWindow(workingDirectory: nil) }
        finishOpeningInitialWindows(finishingWorkspaceStartup: false)
        loadWorkspacesInBackground()
    }

    private func loadWorkspacesInBackground() {
        let templates = workspaces.store
        PathProbe.run { [weak self] in
            let snapshot =
                PathProbe.answer(timeout: SessionRestore.directoryCheckTimeout) {
                    templates.load()
                } ?? .failed(.timeout)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.workspaces.install(snapshot)
                self.finishWorkspaceStartup()
            }
        }
    }

    private func finishInitialRestore(_ decision: SessionRestore.RestoreDecision?, store: SessionRestore) {
        switch decision {
        case nil:
            // Unknown, not empty: saving now could write a fresh window over
            // an arrangement nobody could read. Held until the file answers.
            layoutPersistenceSuspended = true
            openFreshInitialWindow()
            rereadRestoreDecision(store: store, attempt: 1)
        case .skipAfterFailure:
            layoutPersistenceSuspended = true
            // Always a window here: it carries the sheet that says why.
            let controller = openFreshInitialWindow(evenForFolder: true)
            layoutWrites.async { [weak self, weak controller] in
                let archived = (try? store.setAsideFailedRestore()) != nil
                Task { @MainActor [weak self, weak controller] in
                    guard let self else { return }
                    self.layoutPersistenceSuspended = !archived
                    self.noteLayoutChanged()
                    guard let window = controller?.window, window.isVisible else { return }
                    let alert = NSAlert()
                    alert.messageText = L10n.text("restore.failed.title")
                    let message = archived ? "restore.failed.archived" : "restore.failed.preserved"
                    let path = archived ? store.failedRestoreURL.path : store.fileURL.path
                    alert.informativeText = L10n.format(message, path)
                    alert.present(for: window) { _ in }
                }
            }
        case .nothingToRestore:
            layoutWrites.async { try? store.preserveUnreadState() }
            openFreshInitialWindow()
        case .restore(let saved):
            PathProbe.directories(
                among: saved.flatMap { $0.layout.validated().directories },
                timeout: SessionRestore.directoryCheckTimeout
            ) { [weak self] existing in
                guard let self else { return }
                let states = SessionRestore.droppingMissingDirectories(saved, existing: existing)
                self.layoutWrites.async { [weak self] in
                    if store.holdsNewerState() { try? store.preserveUnreadState() }
                    store.beginRestore()
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !self.restoreWindows(states), !self.launchedForFolder {
                            self.openWindow(workingDirectory: nil)
                        }
                        self.layoutWrites.async { store.endRestore() }
                        self.finishOpeningInitialWindows()
                    }
                }
            }
        }
    }

    /// The launch's own window, unless a folder named from outside opens
    /// one instead.
    @discardableResult
    private func openFreshInitialWindow(evenForFolder: Bool = false) -> TerminalWindowController? {
        isWaitingForRestore = false
        let controller = evenForFolder || !launchedForFolder ? openWindow(workingDirectory: nil) : nil
        finishOpeningInitialWindows()
        return controller
    }

    /// What a launch does once its first windows are up.
    private func finishOpeningInitialWindows(finishingWorkspaceStartup: Bool = true) {
        initialWindowsOpened = true
        isWaitingForRestore = false
        if finishingWorkspaceStartup { finishWorkspaceStartup() }
        openFoldersAwaitingLaunch()
        #if DEBUG
        if CommandLine.arguments.contains("--sftp-preview") { SFTPBrowserController.showDevelopmentPreview() }
        if CommandLine.arguments.contains("--glass-preview") { GlassAppearancePreview.show() }
        if CommandLine.arguments.contains("--tab-preview"), let window = terminalWindowControllers.first?.window {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak window] in
                guard let self, let window else { return }
                window.terminalSplit?.splitRight(nil)
                self.newTab(beside: window, sender: nil)
                self.newTab(beside: window, sender: nil)
                window.makeKeyAndOrderFront(nil)
            }
        }
        if CommandLine.arguments.contains("--pane-preview"),
           let split = terminalWindowControllers.first?.window?.terminalSplit {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                split.splitRight(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { split.splitDown(nil) }
            }
        }
        #endif
    }

    /// The setting, plus an escape hatch the UI tests set so each launch
    /// doesn't reopen the previous test's windows. A real launch never has it.
    static var isRestoreEnabled: Bool {
        guard !DiagnosticsEnvironment.isWindowRestoreSuppressed() else { return false }
        guard ConfigurationStore.shared.hasResolvedConfiguration else { return false }
        return ConfigurationStore.shared.configuration.restoreWindows
    }

    /// Reopens these windows and splits; false when nothing was. Their
    /// directories have been checked, so no pane checks one again at its spawn.
    private func restoreWindows(_ states: [WindowState]) -> Bool {
        var opened = 0
        let groups = WorkspaceRestore.resolve(
            Self.restoredWindows(states), in: workspaces.snapshot,
            live: Set(terminalWindowControllers.compactMap(\.workspaceID)))
        for group in groups {
            let ordered = group.states
            guard let first = ordered.first else { continue }
            let controller = makeWindowController(setup: SplitViewController.Setup(
                restore: first, directoriesChecked: true, deferRestoredShellSpawn: true))
            controller.restoreTabs(ordered.dropFirst(), selectedIndex: ordered.firstIndex(where: \.isSelectedTab))
            if let id = group.workspaceID, !workspaces.bind(id, to: controller) {
                if workspaces.snapshot.canRejectMissingClaims || workspaces.snapshot[id] != nil {
                    for tab in controller.tabs { tab.clearWorkspaceIdentity() }
                } else {
                    workspaces.keepUnverifiedClaim(id, on: controller)
                }
            }
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            opened += 1
        }
        return opened > 0
    }

    private func finishWorkspaceStartup() {
        for controller in terminalWindowControllers {
            if let id = controller.workspaceID { _ = workspaces.bind(id, to: controller) }
        }
        workspaces.finishStartup()
    }

    /// Saved states as windows, each its tabs in saved order (D30): one
    /// window per tab group, in the order its first tab was saved; a state
    /// with no group is a window of its own.
    ///
    /// A group is its identity and its frame together. Arrangements saved
    /// with macOS's own tabs gave every group the same identity — the
    /// windows' shared `tabbingIdentifier` — and only the frame, which
    /// every tab of one window shares, tells two of those windows apart.
    static func restoredWindows(_ states: [WindowState]) -> [[WindowState]] {
        var windows: [[WindowState]] = []
        var groupIndex: [String: Int] = [:]
        for state in states {
            let frame = state.frame
            let key = state.tabGroupID.map { "\($0)|\(frame.x),\(frame.y),\(frame.width),\(frame.height)" }
            if let key, let index = groupIndex[key] {
                windows[index].append(state)
            } else {
                if let key { groupIndex[key] = windows.count }
                windows.append([state])
            }
        }
        return windows.map { members in members.sorted { ($0.tabIndex ?? 0) < ($1.tabIndex ?? 0) } }
    }

    func saveWindowStates(completion: DispatchGroup? = nil) {
        guard !layoutPersistenceSuspended, !isWaitingForRestore else { return }
        guard ConfigurationStore.shared.hasResolvedConfiguration else { return }
        let store = SessionRestore.standard
        guard Self.isRestoreEnabled else {
            layoutWrites.async(group: completion) { store.clear() }
            return
        }
        let states = terminalWindowControllers.flatMap(\.restorableStates)
        // A quit that already closed every window or already queued the final
        // snapshot must not write an empty or duplicate file, but still must
        // attach a barrier to `completion` so termination waits for prior writes.
        if isTerminating, states.isEmpty || (completion != nil && didQueueTerminationSave) {
            if let completion { layoutWrites.async(group: completion) {} }
            return
        }
        layoutWrites.async(group: completion) { store.save(states) }
    }

    // MARK: - Keeping the arrangement current

    /// The quiet time before the arrangement is written: a drag is one write,
    /// and a crash loses at most the last gesture.
    private static let layoutSaveDelay: TimeInterval = 0.5

    /// Schedules a debounced session-restore write and, when a specific
    /// workspace window changed, a debounced workspace auto-save.
    @objc func noteLayoutChanged() {
        noteSessionStateChanged()
    }

    func noteLayoutChanged(for controller: TerminalWindowController) {
        noteSessionStateChanged()
        if controller.workspaceID != nil {
            workspaces.scheduleAutoSave(for: controller)
        }
    }

    @objc func windowDidResizeForPersistence(_ note: Notification) {
        noteSessionStateChanged()
        guard !isClampingWorkspaceFrame,
            let window = note.object as? NSWindow,
            let controller = window.windowController as? TerminalWindowController,
            controller.workspaceID != nil
        else { return }
        workspaces.scheduleAutoSave(for: controller)
    }

    /// Schedules a debounced `SessionRestore` write. Saving only at quit lost
    /// everything on a crash — the case restore exists for.
    @objc func noteSessionStateChanged() {
        guard Self.isRestoreEnabled else { return }
        pendingLayoutSave?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingLayoutSave = nil
            self.saveWindowStates()
        }
        pendingLayoutSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.layoutSaveDelay, execute: item)
    }

    /// AppKit restoration is off: a live process isn't a document.
    /// `SessionRestore` saves the arrangement instead.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return false
    }
}

// MARK: - Saving from a menu

extension AppDelegate {
    /// A menu has no status row to say a write failed, as Settings does, so it
    /// says so here: the tick would simply stay where it was, and a toast
    /// claiming the change happened would be worse. Returns whether it saved.
    @discardableResult
    func saveFromMenu(_ change: @escaping (inout Configuration) -> Void) -> Bool {
        Self.save(change, to: .shared) {
            NSApp.keyWindow?.terminalSplit?.focusedPane?.terminalView?.showToast(
                L10n.text("toast.settingNotSaved"), kind: .warning)
        }
    }

    static func save(
        _ change: @escaping (inout Configuration) -> Void, to store: ConfigurationStore, onFailure: () -> Void
    ) -> Bool {
        guard store.update(change) else {
            onFailure()
            return false
        }
        return true
    }
}
