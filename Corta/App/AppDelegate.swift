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

@main
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// The entry point. No nib: the delegate is created here, and builds the
    /// menu bar (`installMenus`) and the first window
    /// (`applicationDidFinishLaunching`) itself. `NSApplication`'s reference
    /// to it is weak, so its lifetime is extended across the run loop
    /// explicitly; a local alone is not guaranteed to live past its last use.
    static func main() {
        // Started by an SFTP connection's ssh as its `SSH_ASKPASS`: carry the
        // question to the running app and exit, before any UI exists.
        if let status = SSHAskpassClient.runIfInvoked() { exit(status) }
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) {
            _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
        }
    }

    /// Nothing else retains a window controller, and dropping one takes its
    /// window and session down.
    var windowControllers: [NSWindowController] = []
    let workspaces = WorkspaceCoordinator()
    var workspaceBrowser: WorkspaceBrowser?
    var workspaceCreationPanel: WorkspaceCreationPanel?
    var projectsPanel: RemoteProjectsPanel?
    weak var workspaceMenu: NSMenu?
    var failuresPanel: RecentFailuresPanel?
    var workspaceSearchPanel: WorkspaceSearchPanel?
    weak var fileMenu: NSMenu?
    /// The terminal windows, in opening order.
    var terminalWindowControllers: [TerminalWindowController] {
        windowControllers.compactMap { $0 as? TerminalWindowController }
    }
    /// The debounced arrangement write; see `noteLayoutChanged`.
    var pendingLayoutSave: DispatchWorkItem?
    let layoutWrites = DispatchQueue(label: "Corta.WindowLayout", qos: .utility)
    var layoutPersistenceSuspended = false
    /// Set at quit, so closing windows don't save an empty arrangement over
    /// the one just flushed.
    var isTerminating = false
    /// Set once `beginTerminationSave()` queues the final snapshot write so
    /// `applicationWillTerminate` can wait on that write without writing twice.
    var didQueueTerminationSave = false
    /// Set while opening or clamping a workspace window to the current display
    /// so passive screen adjustments do not overwrite its saved size.
    var isClampingWorkspaceFrame = false
    /// A quit confirmation sheet is up; see `applicationShouldTerminate`.
    var isAskingToTerminate = false
    /// A folder was named from outside before the first windows opened
    /// (`AppDelegate+Folders.swift`): that folder's window stands in for the
    /// fresh one a launch would otherwise open.
    var launchedForFolder = false
    /// The first windows — restored or fresh — are up; until then a checked
    /// folder request waits in `foldersAwaitingLaunch`, so a restore does not
    /// bury its window.
    var initialWindowsOpened = false
    var foldersAwaitingLaunch: [(outcomes: [FolderRequest.Outcome], excess: Int)] = []

    /// File > New Window (⌘N).
    @objc func newDocument(_: Any?) {
        openWindow(workingDirectory: nil)
    }

    /// The one route for opening a window (⌘N, a Dock click, a folder from
    /// Finder or the Dock). `workingDirectory` is a spawn cwd, never written
    /// to the child's stdin.
    @discardableResult
    func openWindow(workingDirectory: String?) -> TerminalWindowController? {
        open(setup: SplitViewController.Setup(workingDirectory: workingDirectory))
    }

    /// A tracked window born from `setup`, cascaded and shown.
    @discardableResult
    func open(setup: SplitViewController.Setup) -> TerminalWindowController? {
        let controller = makeWindowController(setup: setup)
        cascade(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    /// Cascades a new window from the key window and keeps it on screen.
    func cascade(_ controller: TerminalWindowController) {
        guard let window = controller.window else { return }
        if let previous = NSApp.keyWindow, previous !== window {
            window.setFrameTopLeftPoint(
                NSPoint(x: previous.frame.minX + 24, y: previous.frame.maxY - 24))
        }
        window.setFrame(
            WindowState.Frame(window.frame).onScreen(preferredScreen: window.screen, minimumSize: .zero),
            display: false)
    }

    /// File > New Tab (⌘T): a tab of the key window (D30).
    @objc func newTab(_ sender: Any?) {
        newTab(beside: NSApp.keyWindow, sender: sender)
    }

    /// A new tab in `existing`'s group, or a new window without one. The
    /// toolbar's button names its own window: the key window is nil while
    /// Corta is inactive, and the tab would have opened as a window.
    func newTab(beside existing: NSWindow?, sender: Any?) {
        // A tab of the window that asked (D30); with none, a window.
        if let owner = existing?.windowController as? TerminalWindowController {
            owner.addTab()
            owner.window?.makeKeyAndOrderFront(sender)
            return
        }
        let controller = makeWindowController()
        guard let window = controller.window else { return }
        cascade(controller)
        controller.showWindow(sender)
        window.makeKeyAndOrderFront(sender)
    }

    /// One tracked terminal window controller, its root pane spawned from
    /// `setup` and its window sized, not yet shown.
    func makeWindowController(
        setup: SplitViewController.Setup = .init()
    ) -> TerminalWindowController {
        let controller = TerminalWindowController(setup: setup)
        track(controller)
        return controller
    }

    /// Retains `controller` until its window closes.
    func track(_ controller: NSWindowController) {
        guard !windowControllers.contains(controller) else { return }
        windowControllers.append(controller)
        if let terminal = controller as? TerminalWindowController {
            terminal.updateWorkspaceToolbar(hasRecords: !workspaces.snapshot.records.isEmpty)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification, object: controller.window)
        // Moves, resizes and a change of selected tab (the tab's window
        // becomes main) coalesce into one debounced session-restore write.
        // Only user window resizes trigger workspace auto-save.
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidResizeForPersistence(_:)),
            name: NSWindow.didResizeNotification, object: controller.window)
        for name in [
            NSWindow.didMoveNotification,
            NSWindow.didBecomeMainNotification,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(noteSessionStateChanged), name: name,
                object: controller.window)
        }
        noteSessionStateChanged()
    }

    @objc private func windowWillClose(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        // Window closes bypass `SplitViewController.closePane`, so tear the
        // sessions and observers down here.
        if windowControllers.contains(where: { $0.window === window }) {
            // Quit saves after this close on some paths. Clearing identity
            // here would write the restored window back as unbound.
            if !isTerminating, let controller = window.windowController as? TerminalWindowController {
                workspaces.flushAutoSave(for: controller)
                workspaces.detach(controller)
            }
            if let controller = window.windowController as? TerminalWindowController {
                let udid = controller.currentSimulatorUDID()
                let isUsedElsewhere = udid.map { target in
                    terminalWindowControllers.contains { other in
                        other !== controller
                            && other.currentSimulatorUDID()?.caseInsensitiveCompare(target) == .orderedSame
                    }
                } ?? false
                let shouldShutdown = udid.map {
                    !isUsedElsewhere && SimulatorLifecycleTracker.shared.isOwnedByCorta(udid: $0)
                } ?? false
                if shouldShutdown, let udid {
                    SimulatorLifecycleTracker.shared.markShutdown(udid: udid)
                }
                controller.closeSimulatorSidebar(shutdown: shouldShutdown)
            }
            for split in window.terminalSplits { split.teardown() }
        }
        windowControllers.removeAll { $0.window === window }
        for name in [
            NSWindow.willCloseNotification, NSWindow.didResizeNotification,
            NSWindow.didMoveNotification, NSWindow.didBecomeMainNotification,
        ] {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
        // Not at quit, where the last close would save an empty arrangement.
        if !isTerminating { noteSessionStateChanged() }
    }

    // MARK: - Settings

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show(sender)
    }

    @objc func showThemeEditor(_ sender: Any?) { SettingsWindowController.shared.showThemeEditor(sender) }
    @objc func showHostDetails(_ sender: Any?) { SettingsWindowController.shared.showHostDetails(sender) }

    @objc func showCommandPalette(_ sender: Any?) {
        CommandPaletteController.shared.show(sender)
    }

    // MARK: - System entry points

    /// Writes the config file, the setting's only store; `SecureInput`
    /// follows the file.
    @objc func toggleSecureKeyboardEntry(_: Any?) {
        let turningOn = !ConfigurationStore.shared.configuration.secureKeyboardEntry
        guard saveFromMenu({ $0.secureKeyboardEntry = turningOn }) else { return }
        // A toast, because the effect itself is invisible.
        let key = turningOn ? "secureInput.toast.on" : "secureInput.toast.off"
        NSApp.keyWindow?.terminalSplit?
            .focusedPane?.terminalView?.showToast(L10n.text(key))
    }

    @objc func selectTheme(_ sender: NSMenuItem) {
        let themes = Theme.all(in: ConfigurationStore.shared.configuration)
        guard sender.tag < themes.count else { return }
        saveFromMenu { $0.setTheme(themes[sender.tag].name) }
    }

    @objc func selectAppearance(_ sender: NSMenuItem) {
        let appearance = Configuration.Appearance.allCases[sender.tag]
        saveFromMenu { $0.appearance = appearance }
    }

    @objc func nextWaitingPane(_: Any?) { AgentDirectory.jumpToNextWaitingPane() }

    /// Ticks the live theme and appearance as the menu opens.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let available = workspaceAvailability(menuItem.action, in: NSApp.keyWindow) {
            if TerminalCommand.workspaceSaveCommands.contains(where: { menuItem.action == $0.action }) {
                menuItem.isHidden = !available
            }
            return available
        }
        let configuration = ConfigurationStore.shared.configuration
        switch menuItem.action {
        case #selector(nextWaitingPane(_:)):
            return AgentDirectory.canJumpToNextWaitingPane
        case #selector(selectTheme(_:)):
            let themes = Theme.all(in: configuration)
            menuItem.state =
                menuItem.tag < themes.count
                && themes[menuItem.tag].name == configuration.themeName(dark: AppearanceController.shared.isDark)
                ? .on : .off
        case #selector(selectAppearance(_:)):
            menuItem.state =
                Configuration.Appearance.allCases[menuItem.tag] == configuration.appearance
                ? .on : .off
        case #selector(toggleSecureKeyboardEntry(_:)):
            menuItem.state = configuration.secureKeyboardEntry ? .on : .off
        default:
            break
        }
        return true
    }

    /// Runs before the first window exists, so it opens with the right theme
    /// rather than re-theming a frame later.
    func applicationWillFinishLaunching(_ notification: Notification) {
        #if CORTA_HEADLESS_TESTS
        // Command-line CPU/Metal tests must not activate a window, start a
        // shell or alter secure input on the user's desktop.
        NSApp.setActivationPolicy(.prohibited)
        return
        #endif
        _ = ConfigurationStore.shared
        _ = UpdateController.shared
        AppearanceController.shared.start()
        // Before any window: Secure Keyboard Entry must see the first window
        // become key.
        SecureInput.shared.start()
        installMenus()
        // Before launching finishes: a service that launched Corta is
        // delivered as soon as it has (`AppDelegate+Folders.swift`).
        NSApp.servicesProvider = self
        // Before any window, so a move-and-relaunch never spawns a shell first.
        ApplicationsFolderMover.promptIfNeeded()
    }

    var stallTimer: Timer?
    var droppedFilesExpiryTimer: Timer?
    private var simulatorCLIObserver: NSObjectProtocol?
    /// Saved windows are about to open (`openInitialWindows`).
    var isWaitingForRestore = false
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        if let stall = DiagnosticsEnvironment.mainStall() {
            let timer = Timer(timeInterval: stall.periodMilliseconds / 1000, repeats: true) { _ in
                Thread.sleep(forTimeInterval: stall.milliseconds / 1000)
            }
            stallTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        #if CORTA_HEADLESS_TESTS
        return
        #endif
        // Off the main thread: a listing of the temporary directory.
        // A staged launch does not own the installed app's shared temporary files.
        if AppPaths.stageDirectory == nil {
            DispatchQueue.global(qos: .utility).async { ZshBootstrap.removeStaleFolders() }
            DispatchQueue.global(qos: .utility).async { SSHAskpassBroker.pruneAbandoned() }
            DispatchQueue.global(qos: .utility).async { CortaSocketServer.pruneAbandoned() }
            DispatchQueue.global(qos: .utility).async { SimulatorTempStorage.pruneAbandoned() }
        }
        syncSimulatorCLIServer()
        simulatorCLIObserver = NotificationCenter.default.addObserver(
            forName: ConfigurationStore.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSimulatorCLIServer() }
        }
        DispatchQueue.global(qos: .utility).async { FileDropStorage.cleanUpAtLaunch() }
        startDroppedFilesExpiryTimer()
        sweepAbandonedStateFiles()
        openInitialWindows()
        // A notification click jumps back to its command
        // (`AppDelegate+Notifications.swift`).
        UNUserNotificationCenter.current().delegate = self
    }

    /// Starts or stops the opt-in local IPC socket server to match `simulator-cli`.
    func syncSimulatorCLIServer() {
        if ConfigurationStore.shared.configuration.simulatorCLI {
            CortaSocketServer.shared.start()
        } else {
            CortaSocketServer.shared.stop()
        }
    }

    // MARK: - Reopening

    /// A Dock click with no window open opens one; Corta keeps running with
    /// no windows, and otherwise there was no way back but ⌘N.
    func applicationShouldHandleReopen(
        _ sender: NSApplication, hasVisibleWindows: Bool
    ) -> Bool {
        guard !hasVisibleWindows, !isWaitingForRestore else { return true }
        newDocument(sender)
        return false
    }

}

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
        guard Self.isRestoreEnabled else {
            isWaitingForRestore = false
            if !launchedForFolder { openWindow(workingDirectory: nil) }
            finishOpeningInitialWindows(finishingWorkspaceStartup: false)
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

    @objc private func windowDidResizeForPersistence(_ note: Notification) {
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
    func saveFromMenu(_ change: (inout Configuration) -> Void) -> Bool {
        Self.save(change, to: .shared) {
            NSApp.keyWindow?.terminalSplit?.focusedPane?.terminalView?.showToast(
                L10n.text("toast.settingNotSaved"), kind: .warning)
        }
    }

    static func save(
        _ change: (inout Configuration) -> Void, to store: ConfigurationStore, onFailure: () -> Void
    ) -> Bool {
        guard store.update(change) else {
            onFailure()
            return false
        }
        return true
    }
}
