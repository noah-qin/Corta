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
import CortaTerminal
import SwiftUI

/// The command palette: type part of a name, press Return.
///
/// `CommandPaletteModel` filters and selects; `CommandPaletteView` lays
/// out and draws its own glass. This builds the transparent AppKit panel it
/// floats in.
///
/// Commands go through `NSApp.sendAction(_:to:from:)` with a nil target —
/// the responder chain, as a menu item does. The panel closes first, since
/// while it is key the chain would start at the palette.
@MainActor
final class CommandPaletteController: NSWindowController, NSWindowDelegate {
    static let shared = CommandPaletteController()

    let model = CommandPaletteModel()
    /// The window it opened over; the palette is key while up.
    private weak var invokingWindow: NSWindow?
    private var waitingPreviewRefresh: Task<Void, Never>?
    private var previewNeedsRefresh = false
    private var pathCheck: Task<Void, Never>?
    private var checkedStarts = [UUID: [String]]()

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: CommandPaletteView.size),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.level = .floating
        // Clear, so only the view's glass shows; its shape casts the shadow.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = Self.buildContentView(model: model)
        NotificationCenter.default.addObserver(self, selector: #selector(agentsDidChange(_:)),
            name: AgentDirectory.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(waitingScreenDidChange(_:)),
            name: AgentDirectory.waitingScreenDidChange, object: nil)
        connectWorkspaces()
        model.isCommandAvailable = { [weak self] command in
            Self.isAvailable(command.action, in: self?.invokingWindow ?? NSApp.mainWindow, fromPalette: true)
        }
        model.onRun = { [weak self] command in
            // A focus change while dismissing the palette must not redirect
            // private Remote Projects to another window's connection scope.
            let origin = self?.invokingWindow
            self?.close()
            // Once the terminal window is key again. Something may have
            // changed since the list was built: refused or unanswered, it
            // beeps, as a disabled menu item's key does.
            DispatchQueue.main.async {
                guard command != .remoteProjects || NSApp.keyWindow === origin,
                    Self.isAvailable(command.action, in: NSApp.keyWindow, fromPalette: true),
                    NSApp.sendAction(command.action, to: nil, from: nil)
                else {
                    NSSound.beep()
                    return
                }
            }
        }
        model.onAgent = { [weak self] id in
            self?.close()
            AgentDirectory.focus(id)
        }
        model.onMovePane = { [weak self] id in
            self?.close()
            // Once the terminal window is key again.
            DispatchQueue.main.async {
                NSApp.mainWindow?.terminalSplit?.movePane(toTabWithID: id)
            }
        }
        model.onDismiss = { [weak self] in self?.close() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Presenting

    @objc func show(_ sender: Any?) {
        model.clearAgentPanePicker()
        // Asked again while up: the palette is key, and keeps the window it
        // first opened over — taken as its own opener, Esc reopened it.
        if NSApp.keyWindow !== window { invokingWindow = NSApp.keyWindow }
        let source = invokingWindow?.windowController as? TerminalWindowController
        model.workspaces = (NSApp.delegate as? AppDelegate)?.workspaces.items(from: source) ?? []
        model.reset()
        present(sender)
    }

    func pickAgentPane(
        _ targets: [CommandPaletteModel.AgentPaneTarget], in source: NSWindow,
        onPick: @escaping (UUID) -> Void
    ) {
        invokingWindow = source
        model.pickAgentPane(targets)
        model.onPickAgentPane = { [weak self] id in
            self?.close()
            onPick(id)
        }
        present(nil)
    }

    private func present(_ sender: Any?) {
        guard let window else { return }
        if let host = invokingWindow {
            // Centred, a third of the way down, clear of the prompt.
            let frame = window.frame
            window.setFrameOrigin(
                NSPoint(
                    x: host.frame.midX - frame.width / 2,
                    y: host.frame.maxY - frame.height - host.frame.height / 6))
        } else {
            window.center()
        }
        showWindow(sender)
        window.makeKeyAndOrderFront(sender)
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isKeyWindow, let root = window.contentView else { return }
            Self.focusSearch(in: window, root: root)
        }
    }

    static func focusSearch(in window: NSWindow, root: NSView) {
        guard !WorkspaceKeys.isComposing(window.firstResponder) else { return }
        var views = [root]
        while let candidate = views.popLast() {
            if let field = candidate as? NSSearchField, field.isEnabled, !field.isHiddenOrHasHiddenAncestor {
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
                return
            }
            views.append(contentsOf: candidate.subviews)
        }
    }

    /// Escape or a command: the palette hands the keyboard back to the
    /// window it opened over.
    override func close() {
        // Taken first: ordering out resigns key, which clears it.
        let returnTo = invokingWindow
        window?.orderOut(nil)
        returnTo?.makeKeyAndOrderFront(nil)
        invokingWindow = nil
        model.clearAgentPanePicker()
        model.clearSelection()
        waitingPreviewRefresh?.cancel()
        waitingPreviewRefresh = nil
        previewNeedsRefresh = false
        pathCheck?.cancel()
        pathCheck = nil
        checkedStarts = [:]
        model.unavailable = []
    }

    /// Something else took the keyboard — a click in another window, another
    /// app. The palette goes, and that window keeps it: handing it back here
    /// put the opening window over the one just clicked.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, window.isVisible, !window.isKeyWindow else { return }
            if NSApp.isActive && WorkspaceKeys.isComposing(window.firstResponder) { return }
            self.dismissAfterResigningKey()
        }
    }

    private func dismissAfterResigningKey() {
        window?.orderOut(nil)
        invokingWindow = nil
        model.clearAgentPanePicker()
        model.clearSelection()
        waitingPreviewRefresh?.cancel()
        waitingPreviewRefresh = nil
        previewNeedsRefresh = false
        pathCheck?.cancel()
        pathCheck = nil
        checkedStarts = [:]
        model.unavailable = []
    }

    private func connectWorkspaces() {
        NotificationCenter.default.addObserver(self, selector: #selector(workspacesChanged(_:)),
            name: WorkspaceCoordinator.didChange, object: nil)
        model.onWorkspaceMatches = { [weak self] items in
            self?.checkWorkspaceStarts(items)
        }
        model.onWorkspace = { [weak self] row in
            guard let self, let registry = (NSApp.delegate as? AppDelegate)?.workspaces else { return }
            let source = self.invokingWindow?.windowController as? TerminalWindowController
            guard registry.accepts(row, from: source) else {
                self.model.workspacesChanged(registry.items(from: source))
                return
            }
            self.close()
            registry.choose(row, from: source)
        }
    }

    @objc private func workspacesChanged(_ notification: Notification) {
        guard window?.isVisible == true, let registry = (NSApp.delegate as? AppDelegate)?.workspaces,
            notification.object as? WorkspaceCoordinator === registry else { return }
        let items = registry.items(from: invokingWindow?.windowController as? TerminalWindowController)
        model.workspacesChanged(items)
    }

    private func checkWorkspaceStarts(_ items: [WorkspaceItem]) {
        var starts = [UUID: [String]]()
        for item in items where item.action == .open {
            starts[item.id] = item.record.panes.compactMap { $0.start.kind == .local ? $0.start.directory : nil }
        }
        guard checkedStarts != starts else { return }
        checkedStarts = starts
        pathCheck?.cancel()
        model.unavailable = []
        let paths = Set(starts.values.joined())
        guard !paths.isEmpty else { return }
        pathCheck = Task { [weak self, starts] in
            let probe = await WorkspaceReview.probeAsync(paths)
            guard !Task.isCancelled else { return }
            self?.model.unavailable = WorkspaceReview.unavailableIDs(starts: starts, probe: probe)
        }
    }

    @objc private func agentsDidChange(_ notification: Notification) {
        guard window?.isVisible == true else { return }
        // Progress ticks several times a second and does not change a row.
        if notification.userInfo?[AgentDirectory.progressOnlyUserInfoKey] as? Bool == true { return }
        model.rebuildAgentSection(changedPane: notification.object as? UUID)
        if let paneID = notification.object as? UUID {
            scheduleWaitingPreview(for: paneID)
        }
    }

    @objc private func waitingScreenDidChange(_ notification: Notification) {
        guard let paneID = notification.object as? UUID else { return }
        scheduleWaitingPreview(for: paneID)
    }

    private func scheduleWaitingPreview(for paneID: UUID) {
        guard window?.isVisible == true, paneID == model.previewPaneID else { return }
        previewNeedsRefresh = true
        guard waitingPreviewRefresh == nil else { return }
        waitingPreviewRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(125))
            guard !Task.isCancelled, let self else { return }
            previewNeedsRefresh = false
            defer {
                if !Task.isCancelled {
                    waitingPreviewRefresh = nil
                    if previewNeedsRefresh, let selected = model.previewPaneID {
                        scheduleWaitingPreview(for: selected)
                    }
                }
            }
            guard window?.isVisible == true, let selected = model.previewPaneID,
                let session = AgentDirectory.waitingSession(for: selected) else { return }
            let generation = model.previewGeneration
            let lines = await Task.detached(priority: .utility) {
                AgentScreenPreview.lines(in: session.visibleScreenSnapshot())
            }.value
            guard !Task.isCancelled, AgentDirectory.waitingSession(for: selected) === session else { return }
            model.applyAgentPreview(lines, generation: generation)
        }
    }

    // MARK: - Availability

    /// Whether `action` sent from `window` reaches something that accepts it:
    /// its target found along the window's own responder chain — not the
    /// palette's, which is key while it is up — then the window's delegate,
    /// the application and its delegate, and that target's menu validation.
    static func isAvailable(_ action: Selector, in window: NSWindow?, fromPalette: Bool = false) -> Bool {
        guard let target = target(for: action, in: window) else { return false }
        if let delegate = target as? AppDelegate, let result = delegate.workspaceAvailability(action, in: window) {
            return result
        }
        if fromPalette, action == #selector(PaneShellIntegration.openFileReferenceInCommand(_:)),
            let pane = target as? TerminalPaneViewController {
            return pane.shell.canScanCommandReference
        }
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
        if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
        return true
    }

    private static func target(for action: Selector, in window: NSWindow?) -> AnyObject? {
        var responder: NSResponder? = window?.firstResponder ?? window
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        if let delegate = window?.delegate, delegate.responds(to: action) { return delegate }
        if NSApp.responds(to: action) { return NSApp }
        if let delegate = NSApp.delegate, delegate.responds(to: action) { return delegate }
        return nil
    }

    // MARK: - Layout

    private static func buildContentView(model: CommandPaletteModel) -> NSView {
        let hosting = NSHostingView(rootView: CommandPaletteView(model: model))
        // The panel is titled, for key status, with its titlebar hidden under
        // the content; left in, the titlebar's safe area pushed the search
        // field a whole titlebar height down from the top edge.
        hosting.safeAreaRegions = []
        return hosting
    }
}
