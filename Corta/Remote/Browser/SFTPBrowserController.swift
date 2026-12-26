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
import CortaSFTP
import CortaTerminal
import SwiftUI

/// Hosts `SFTPBrowserView` in a floating window, one per host, the
/// `CommandHistoryController` pattern with a registry instead of a single
/// shared window: a shared window re-targeted at another pane would either
/// abandon live transfers or lie about which host they belong to, so each
/// host keeps its own window (and session) for as long as it is open.
///
/// The controller owns everything AppKit: the window, the title, the file
/// panels (injected into the model as closures, so the model — and its
/// tests — never present one), and teardown. Closing the window closes
/// the connection and cancels its transfers.
@MainActor
final class SFTPBrowserController: NSWindowController, NSWindowDelegate {
    /// Open windows, keyed by the host they are connected to (or will be,
    /// once a `.remoteUnknown` launch's user-entered host connects).
    private static var byHost: [String: SFTPBrowserController] = [:]
    /// Windows not yet connected to anything — kept alive here until they
    /// connect (and move to `byHost`) or close.
    private static var unconnected: [ObjectIdentifier: SFTPBrowserController] = [:]

    let model: SFTPBrowserModel

    /// Opens the browser for a pane in `state`. Only called for `.remote`,
    /// `.connected` and `.remoteUnknown` — `PaneRemote.canBrowseFiles` gates the menu
    /// item — and anything else is refused here as well, because a window
    /// over a local pane would be a silent local file manager wearing a
    /// remote UI.
    static func show(for state: PaneRemoteState, isPrivate: Bool = false) {
        if isPrivate {
            showPrivate(state)
            return
        }
        switch state {
        case .remote(let reported, let directory, _):
            // Child output: a bare host or `user@host`, never a port or a
            // key, and named from here on as Corta names it.
            guard let host = SSHTarget.named(reported)?.key else { return }
            if let open = byHost[host] {
                open.present()
                return
            }
            if RemoteHostConsent.isConfirmed(host) {
                let controller = SFTPBrowserController(host: host, startDirectory: directory)
                byHost[host] = controller
                controller.present()
                return
            }
            // The host is the remote shell's own report — child output,
            // not something the user typed (`RemoteHostConsent`). The first
            // connection to it is asked, with the name prefilled and
            // editable and its provenance stated; the answer is remembered
            // for the run.
            let controller = SFTPBrowserController(
                host: nil, startDirectory: directory, suggestedHost: host)
            unconnected[ObjectIdentifier(controller)] = controller
            controller.present()
        case .connected(let key, let directory):
            // The destination the user typed into the connect sheet — their
            // own consent, as `open` takes it — in the directory the far end
            // reported, if it has.
            guard let target = SSHTarget(key: key) else { return }
            open(target, startDirectory: directory)
        case .remoteUnknown:
            // The host is genuinely not known, and the rule stands:
            // never the launcher's argv (aliases and `~/.ssh/config` names
            // read back wrong), never the screen. The window asks.
            let controller = SFTPBrowserController(host: nil, startDirectory: nil)
            unconnected[ObjectIdentifier(controller)] = controller
            controller.present()
        case .local, .unknown:
            return
        }
    }

    /// The connect sheet's SFTP answer: a destination the user typed or
    /// picked, which is consent to connect to it. An open window for the
    /// same target — user, port and key alike — is brought forward rather
    /// than a second session started; another key is another window.
    static func open(_ target: SSHTarget, startDirectory: String? = nil, isPrivate: Bool = false) {
        if isPrivate {
            showPrivate(.connected(target: target.key, directory: startDirectory))
            return
        }
        let host = target.key
        if let open = byHost[host] {
            open.present()
            return
        }
        RemoteHostConsent.confirm(host)
        let controller = SFTPBrowserController(host: host, startDirectory: startDirectory)
        byHost[host] = controller
        controller.present()
    }

    #if DEBUG
    @discardableResult
    static func showDevelopmentPreview() -> NSWindow? {
        let model = SFTPBrowserModel(host: "demo.invalid", startDirectory: "/home/demo") { _ in
            SFTPPreviewClient()
        }
        model.isDevelopmentPreview = true
        model.transferQueue.installDevelopmentPreview()
        let controller = SFTPBrowserController(host: nil, startDirectory: nil, previewModel: model)
        unconnected[ObjectIdentifier(controller)] = controller
        controller.present()
        return controller.window
    }
    #endif

    private init(
        host: String?, startDirectory: String?, suggestedHost: String? = nil,
        previewModel: SFTPBrowserModel? = nil, isPrivate: Bool = false
    ) {
        model = previewModel ?? SFTPBrowserModel(
            host: host, startDirectory: startDirectory, suggestedHost: suggestedHost)
        model.isPrivate = isPrivate
        let window = Self.makeWindow()
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(
            rootView: SFTPBrowserView(model: model))
        let isPreview = previewModel != nil
        // The host is the title — it is what the window is about — and the
        // path is the breadcrumb's, not repeated here.
        model.onTitleChange = { [weak window] title in
            let standard = isPreview ? L10n.text("ui.demo.windowTitle") : title
            window?.title = isPrivate ? L10n.text("privacy.window") : standard
            window?.subtitle = isPreview ? "demo.invalid" : "SFTP"
        }
        model.publishTitle()
        if isPreview { return }
        installConnectionCallbacks()
        installFileCallbacks()
    }

    /// The browser window. Internal so tests host the same chrome the
    /// user sees: unified toolbar, miniaturizable, and the minimum size.
    static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Found by tests and Accessibility whatever host names the window.
        window.identifier = NSUserInterfaceItemIdentifier("Corta.SFTPBrowser")
        // Wide enough that the toolbar — Back and Forward, the title, the
        // path, the transfer actions and More — never overflows into a
        // chevron at the size the window opens at.
        window.minSize = NSSize(width: 720, height: 360)
        window.toolbarStyle = .unified
        return window
    }

    private var refusalObserver: NSObjectProtocol?

    /// One window per host: the registry the model consults before and
    /// after it connects.
    private func installConnectionCallbacks() {
        // A password refused in the dialog ends the attempt; this window
        // goes back to its host field, not to a failure it did not have.
        refusalObserver = NotificationCenter.default.addObserver(
            forName: SSHAskpassPrompter.refusedNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let host = notification.object as? String
            MainActor.assumeIsolated {
                if let host { self?.model.passwordRefused(host: host) }
            }
        }
        let scope: RemoteProjectsPanel.Scope = model.isPrivate ? .privateWindow : .regular
        model.onEditProject = { project in
            (NSApp.delegate as? AppDelegate)?.showRemoteProjects(for: project.id, editing: project, scope: scope)
        }
        guard !model.isPrivate else { return }
        model.shouldStartConnection = { [weak self] host in
            guard let self else { return false }
            if let existing = Self.byHost[host], existing !== self {
                self.close()
                existing.present()
                return false
            }
            // Reserve ownership before the async connection begins.
            Self.byHost[host] = self
            return true
        }
        model.onConnected = { [weak self] host in
            guard let self else { return }
            Self.unconnected.removeValue(forKey: ObjectIdentifier(self))
            Self.byHost[host] = self
            // Connected means the user pressed Connect with this name in
            // front of them (or the name was confirmed earlier this run).
            RemoteHostConsent.confirm(host)
            if let target = SSHTarget(key: host) { RecentHostsStore.shared.record(target) }
        }
        model.onHostAbandoned = { [weak self] host in
            guard let self else { return }
            if Self.byHost[host] === self { Self.byHost.removeValue(forKey: host) }
            Self.unconnected[ObjectIdentifier(self)] = self
        }
    }

    /// The pickers and the Edit row action.
    private func installFileCallbacks() {
        model.pickUploadFiles = { [weak self] in await self?.pickUploadFiles() ?? [] }
        model.pickDownloadDestination = { [weak self] entries in
            await self?.pickDownloadDestination(for: entries)
        }
        // Remote editing — the Edit row action, run through the shared
        // coordinator so browser- and pane-initiated edits of the same
        // remote file land on the same managed copy.
        guard !model.isPrivate else { return }
        model.onEditFile = { [weak model] entry in
            guard let model, let host = model.host else { return }
            let remotePath = SFTPBrowserModel.joinPath(model.currentPath, entry.name)
            Task {
                do {
                    let result = try await RemoteEditCoordinator.shared.open(
                        host: host, remotePath: remotePath, line: 1, column: nil)
                    // `.editorUnavailable` has already said what to set, with
                    // the settings button; only a launch that failed after a
                    // usable command needs the listing's own notice.
                    if result == .launchFailed {
                        model.listingError = L10n.text("toast.badOpenFileCommand")
                    }
                } catch {
                    let error = SFTPBrowserModel.sftpError(error)
                    model.listingError = SFTPBrowserModel.errorMessage(error, host: host)
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func present() {
        // Only a *decided* host connects on presentation. A window opened
        // on the host-entry step — no host, or a reported one waiting for
        // consent — has its field prefilled, and `connect()` would take
        // that text as the answer; the user's Connect is the answer.
        if model.host != nil { model.connect() }
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.transfers.contains(where: { !$0.isFinished }) else { return true }
        // A sheet is already up — this question, or a conflict, or sign-in.
        // Refusing silently looked like a dead close button: say no, and
        // show what is in the way.
        if let sheet = sender.attachedSheet {
            NSSound.beep()
            sender.makeKeyAndOrderFront(nil)
            sheet.makeKeyAndOrderFront(nil)
            return false
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.text("sftp.close.running")
        alert.addButton(withTitle: L10n.text("close.running.closeAnyway"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        alert.present(for: sender) { [weak sender] response in
            if response == .alertFirstButtonReturn { sender?.close() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if let refusalObserver { NotificationCenter.default.removeObserver(refusalObserver) }
        refusalObserver = nil
        model.disconnect()
        model.removeDragStaging()
        model.removeReceivedDrops()
        Self.unconnected.removeValue(forKey: ObjectIdentifier(self))
        if let host = model.host, Self.byHost[host] === self {
            Self.byHost.removeValue(forKey: host)
        }
    }

    // MARK: - Panels (injected into the model as closures)

    private func pickUploadFiles() async -> [URL] {
        guard let window else { return [] }
        let panel = NSOpenPanel()
        panel.title = L10n.text("sftp.action.upload")
        panel.canChooseFiles = true
        // A chosen folder is a directory transfer — the whole tree, one
        // atomic file at a time, links skipped and reported
        // (`SFTPTransferEngine.uploadDirectory`).
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let response = await panel.beginSheetModal(for: window)
        guard response == .OK else { return [] }
        return panel.urls
    }

    private func pickDownloadDestination(
        for entries: [SFTPBrowserModel.Entry]
    ) async -> SFTPBrowserModel.DownloadDestination? {
        guard let window else { return nil }
        if entries.count == 1, let entry = entries.first, entry.kind != .directory {
            // One file: a save panel, so the local name is the user's to
            // choose, prefilled with the remote one. A directory goes
            // through the folder chooser below and lands as
            // `<chosen>/<name>`.
            let panel = NSSavePanel()
            panel.title = L10n.text("sftp.action.download")
            panel.nameFieldStringValue = SFTPBrowserModel.localFileName(entry.name)
            let response = await panel.beginSheetModal(for: window)
            guard response == .OK, let url = panel.url else { return nil }
            return .file(url)
        }
        let panel = NSOpenPanel()
        panel.title = L10n.text("sftp.action.download")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        let response = await panel.beginSheetModal(for: window)
        guard response == .OK, let url = panel.url else { return nil }
        return .directory(url)
    }
}

extension SFTPBrowserController {
    /// A second project on the same connection must still navigate to
    /// its folder. Only the user's Open SFTP action calls this.
    static func openProject(_ project: RemoteProject, isPrivate: Bool = false) {
        guard let controller = projectBrowser(project, isPrivate: isPrivate) else { return }
        if isPrivate {
            unconnected[ObjectIdentifier(controller)] = controller
        } else {
            let key = project.target.key
            RemoteHostConsent.confirm(key)
            byHost[key] = controller
        }
        controller.present()
    }

    /// Keep project validation and directory selection for private sessions,
    /// but never attach them to a regular browser or its outstanding transfers.
    static func projectBrowser(_ project: RemoteProject, isPrivate: Bool) -> SFTPBrowserController? {
        guard (try? project.checked()) != nil else { return nil }
        let key = project.target.key
        let existing = isPrivate ? nil : byHost[key]
        let controller = existing ?? SFTPBrowserController(host: key, startDirectory: nil, isPrivate: isPrivate)
        guard controller.model.selectProject(project) else {
            if existing == nil { controller.close() }
            return nil
        }
        return controller
    }

    /// An isolated browser never reuses a non-private connection, publishes
    /// its host to the recent list or grants trust to a reported host.
    private static func showPrivate(_ state: PaneRemoteState) {
        let controller: SFTPBrowserController
        switch state {
        case .remote(let name, let path, _):
            guard let suggestion = SSHTarget.named(name)?.key else { return }
            controller = SFTPBrowserController(host: nil, startDirectory: path,
                suggestedHost: suggestion, isPrivate: true)
        case .connected(let key, let path):
            guard SSHTarget(key: key) != nil else { return }
            controller = SFTPBrowserController(host: key, startDirectory: path, isPrivate: true)
        case .remoteUnknown:
            controller = SFTPBrowserController(host: nil, startDirectory: nil, isPrivate: true)
        case .local, .unknown:
            return
        }
        unconnected[ObjectIdentifier(controller)] = controller
        controller.present()
    }
}
