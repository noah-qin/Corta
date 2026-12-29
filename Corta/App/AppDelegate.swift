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
import CortaIPC
import Synchronization
import UserNotifications

@main
class AppDelegate: NSObject, NSApplicationDelegate {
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
    let workspaces: WorkspaceCoordinator

    init(workspaces: WorkspaceCoordinator = WorkspaceCoordinator()) {
        self.workspaces = workspaces
        super.init()
    }

    var workspaceBrowser: WorkspaceBrowser?
    var workspaceCreationPanel: WorkspaceCreationPanel?
    var projectPanels: [RemoteProjectsPanel.Scope: RemoteProjectsPanel] = [:]
    weak var workspaceMenu: NSMenu?
    var failuresPanel: RecentFailuresPanel?
    var workspaceSearchPanel: WorkspaceSearchPanel?
    var quickJumpPanel: QuickJumpPanel?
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
    /// Waiting for a quit confirmation or the final workspace writes.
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
                workspaces.flushAutoSave(for: controller, reason: .close)
                workspaces.detach(controller)
            }
            if let controller = window.windowController as? TerminalWindowController {
                if let sidebar = controller.container.simulatorSidebar {
                    let model = sidebar.model
                    let shutdown = model.device.map {
                        SimulatorLifecycleTracker.shared.canClose($0.udid, releasing: model.windowID)
                    } ?? false
                    SimulatorLifecycleTracker.shared.attach(nil, window: model.windowID)
                    controller.closeSimulatorSidebar(shutdown: shutdown)
                    // Hidden sidebars can return. A closed window cannot retry.
                    SimulatorRecordings.shared.retirePane(sidebar.recordingOwner)
                }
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
        let input = SecureInput.shared
        NSApp.keyWindow?.terminalSplit?.focusedPane?.terminalView?.showToast(
            L10n.text(input.statusMessageKey), kind: input.engaged == turningOn ? .confirmation : .warning)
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

    /// Runs before the first window exists, so it opens with the right theme
    /// rather than re-theming a frame later.
    func applicationWillFinishLaunching(_ notification: Notification) {
        L10n.configureAtLaunch(ConfigurationStore.shared.configuration.appLanguage)
        #if CORTA_HEADLESS_TESTS
        // Command-line CPU/Metal tests must not activate a window, start a
        // shell or alter secure input on the user's desktop.
        NSApp.setActivationPolicy(.prohibited)
        #if DEBUG
        // Build the command tree for menu tests without showing a window.
        installMenus()
        #endif
        #else
        _ = UpdateController.shared
        AppearanceController.shared.start()
        // Before any window: Secure Keyboard Entry must see the first window
        // become key.
        SecureInput.shared.start()
        installMenus()
        TerminalRecall.shared.start()
        // Before launching finishes: a service that launched Corta is
        // delivered as soon as it has (`AppDelegate+Folders.swift`).
        NSApp.servicesProvider = self
        // Before any window, so a move-and-relaunch never spawns a shell first.
        ApplicationsFolderMover.promptIfNeeded()
        #endif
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
        #if !CORTA_HEADLESS_TESTS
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
        #endif
    }

    /// Starts or stops the opt-in local IPC socket server to match `simulator-cli`.
    func syncSimulatorCLIServer() {
        let configuration = ConfigurationStore.shared.configuration
        for tab in terminalWindowControllers.flatMap(\.tabs) {
            for pane in tab.split.panes { pane.simulatorAuthorization.restrict(to: configuration) }
        }
        if configuration.simulatorCLI {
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

extension AppDelegate: NSMenuItemValidation {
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
        case #selector(manageSimulatorPermissions(_:)):
            return NSApp.keyWindow?.terminalSplit?.focusedPane?.isPrivate == false
        case #selector(undoTerminalImport(_:)):
            return TerminalSettingsMigration.shared.canUndo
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
            menuItem.state = SecureInput.shared.menuState
        default:
            break
        }
        return true
    }
}
