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

/// A user-entered destination becomes argv for system OpenSSH, never shell text.
nonisolated enum SSHDestination {
    static func preset(for target: SSHTarget) -> Preset {
        var preset = Preset(name: target.displayName)
        preset.shell = "/usr/bin/ssh"
        preset.arguments = target.sshArguments
        preset.connectTarget = target
        return preset
    }
}

/// What a connect dialog is for: a terminal over SSH, or the file browser
/// over SFTP. One form serves both, so the two read as the same task.
nonisolated enum RemoteConnectMode: Equatable, Sendable {
    case ssh, sftp

    /// The file browser's own host step names itself by this.
    var title: String {
        switch self {
        case .ssh: L10n.text("ui.ssh.title")
        case .sftp: L10n.text("ui.connect.sftp.title")
        }
    }

    var symbol: String {
        switch self {
        case .ssh: "terminal"
        case .sftp: "folder"
        }
    }

    var help: String {
        switch self {
        case .ssh: L10n.text("ui.ssh.help")
        case .sftp: L10n.text("ui.sftp.authHelp")
        }
    }
}

/// The focused pane's own host, offered first: what the toolbar's Files
/// button did in one click, kept one Return away.
struct RemoteConnectPaneFiles {
    /// The host as Corta names it; nil when the pane is remote but no
    /// honest source names it.
    var host: String?
    var open: () -> Void
}

/// Panel that lets active IME composition own Return/Enter/Esc/Arrows and
/// swallows repeated Return/Keypad Enter presses so they never double-submit.
final class RemoteConnectPanel: NSPanel {
    @MainActor
    static func allowAction(consumeReturn: Bool) -> Bool {
        guard !WorkspaceKeys.isComposing(NSApp.keyWindow?.firstResponder) else { return false }
        if let event = NSApp.currentEvent, event.type == .keyDown {
            guard !event.isARepeat else { return false }
            if consumeReturn, event.keyCode == 36 || event.keyCode == 76 {
                WorkspaceKeys.consumeUntilRelease(event)
            }
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let composing = WorkspaceKeys.isComposing(firstResponder)
        let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        if composing, plain, WorkspaceKeys.handles(event.keyCode) { return false }
        if !composing, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76, event.isARepeat {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           !WorkspaceKeys.isComposing(firstResponder),
           event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           event.isARepeat
        {
            return
        }
        super.sendEvent(event)
    }
}

/// The Connect dialog, for a terminal and for files.
///
/// A sheet on the window it was asked from — the toolbar's button, or
/// Settings ▸ Connections — so it reads as part of that window's task; a
/// free-standing panel only when no window is key (the menu, with every
/// window closed). A plain window background either way: Liquid Glass is
/// the control layer floating over content, not a dialog's backdrop.
@MainActor
final class RemoteConnectController: NSWindowController {
    static let shared = RemoteConnectController()
    private let draft = RemoteConnectDraft()
    private(set) weak var sourceWindow: NSWindow?
    private weak var sourcePane: TerminalPaneViewController?
    private var sourceSessionID: UUID?
    private var privateSource = false
    private var selectPreset: ((Preset) -> Void)?

    private init() {
        let window = RemoteConnectPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 260),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let hosting = NSHostingController(
            rootView: RemoteConnectSheet(draft: draft) { [weak self] mode, fields in
                self?.connect(mode: mode, fields: fields)
            })
        hosting.sizingOptions = .preferredContentSize
        window.contentViewController = hosting
        NotificationCenter.default.addObserver(
            self, selector: #selector(sheetParentDidResize(_:)), name: NSWindow.didResizeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// - Parameters:
    ///   - mode: the initially selected connection destination.
    ///   - sender: the control or menu item opening the dialog.
    ///   - paneFiles: the focused pane's host, when it is remote.
    func show(_ mode: RemoteConnectMode, sender: Any?, paneFiles: RemoteConnectPaneFiles? = nil) {
        guard let window else { return }
        if window.isVisible {
            (window.sheetParent ?? window).makeKeyAndOrderFront(sender)
            return
        }
        // A fresh dialog each time: a host left over from the last one is a
        // connection nobody asked for.
        sourceWindow = Self.terminalWindow(
            from: (sender as? NSView)?.window ?? NSApp.keyWindow,
            main: NSApp.mainWindow, ordered: NSApp.orderedWindows)
        let owner = sourceWindow?.windowController as? TerminalWindowController
        privateSource = owner?.isPrivate == true
        sourcePane = owner?.selectedTab?.split.focusedPane
        sourceSessionID = sourcePane?.session?.id
        let target = Self.describeTarget(pane: sourcePane)
        draft.reset(mode: mode, paneFiles: paneFiles, target: target)
        if !target.canReplacePane { draft.inNewWindow = true }
        window.title = L10n.text("ui.connect.title")
        if let parent = NSApp.keyWindow ?? NSApp.mainWindow, parent.isVisible,
            parent.attachedSheet == nil, !(parent is NSPanel)
        {
            updateSheetSize(for: parent)
            parent.beginSheet(window)
        } else {
            draft.sheetSize = nil
            window.center()
            showWindow(sender)
            window.makeKeyAndOrderFront(sender)
        }
        NSApp.activate()
    }

    /// This sheet resolves a pending pane. It cannot offer Files or New
    /// Window, and never consults whichever pane happens to have focus.
    @discardableResult
    func chooseConnection(in parent: NSWindow, selection: @escaping (Preset) -> Void) -> Bool {
        guard let window else { return false }
        if window.isVisible {
            (window.sheetParent ?? window).makeKeyAndOrderFront(nil)
            return false
        }
        guard window.sheetParent == nil, parent.attachedSheet == nil, parent.isVisible else { return false }
        draft.reset(mode: .ssh)
        draft.isPaneChoice = true
        sourceWindow = parent
        sourcePane = nil
        sourceSessionID = nil
        privateSource = (parent.windowController as? TerminalWindowController)?.isPrivate == true
        selectPreset = selection
        window.title = L10n.text("workspace.connect")
        updateSheetSize(for: parent)
        parent.beginSheet(window)
        return true
    }

    @objc private func sheetParentDidResize(_ notification: Notification) {
        guard let parent = notification.object as? NSWindow, parent === window?.sheetParent else { return }
        updateSheetSize(for: parent)
    }

    private func updateSheetSize(for parent: NSWindow) {
        let available = parent.contentLayoutRect.size
        draft.sheetSize = CGSize(width: min(520, max(1, available.width - 16)),
                                 height: max(1, available.height - 12))
    }

    /// Capture before presenting the sheet; focus can change before Connect.
    static func terminalWindow(from source: NSWindow?, main: NSWindow?, ordered: [NSWindow]) -> NSWindow? {
        ([source, main].compactMap { $0 } + ordered).first {
            $0.isVisible && $0.windowController is TerminalWindowController
        }
    }

    static func describeTarget(pane: TerminalPaneViewController?) -> RemoteConnectTarget {
        guard let pane, !pane.didTeardown else { return .newWindowOnly }
        let label = pane.windowTitle.displayedTitle
        let hasOutput: Bool
        if let grid = pane.session?.snapshot() {
            hasOutput = grid.scrollback.count > 0 || grid.cursor.row > 0
                || grid.line(0).cells.contains { $0.scalar > 0x20 }
        } else {
            hasOutput = false
        }
        return RemoteConnectTarget(kind: .replacePane(
            label: label,
            hasOutput: hasOutput,
            requiresConfirmation: pane.hasSessionRequiringCloseConfirmation,
            isConnected: pane.remote.state != .local))
    }

    override func close() {
        selectPreset = nil
        if privateSource {
            draft.fields = SSHTargetFields()
            draft.paneFiles = nil
            draft.problem = nil
        }
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            super.close()
        }
    }

    /// Validated here, at the boundary: a problem keeps the dialog open and
    /// is what it shows. Nil once the dialog may close.
    private func connect(mode: RemoteConnectMode, fields: SSHTargetFields) -> SSHTarget.Problem? {
        let paneFiles = draft.paneFiles
        let capturedWindow = sourceWindow
        let capturedPane = sourcePane
        let capturedSessionID = sourceSessionID
        let capturedPrivate = privateSource
        let selection = selectPreset
        let context = RemoteConnectRouting.Context(
            mode: mode, fields: fields, hasPaneFiles: paneFiles != nil,
            inNewWindow: draft.inNewWindow, target: draft.target, isPaneChoice: draft.isPaneChoice)
        return RemoteConnectRouting.execute(
            context, capturedPaneExists: capturedPane != nil,
            callbacks: .init(
                openPaneFiles: { [weak self] in
                    self?.close()
                    paneFiles?.open()
                },
                openSFTP: { [weak self] target in
                    self?.close()
                    SFTPBrowserController.open(target, isPrivate: capturedPrivate)
                },
                selectPanePreset: { [weak self] preset in
                    self?.close()
                    selection?(preset)
                },
                replacePane: { [weak self] preset in
                    self?.close()
                    (NSApp.delegate as? AppDelegate)?.launchConnection(
                        preset, from: capturedWindow, targetPane: capturedPane,
                        targetSessionID: capturedSessionID, inNewWindow: false, isPrivate: capturedPrivate)
                },
                openNewWindow: { [weak self] preset in
                    self?.close()
                    (NSApp.delegate as? AppDelegate)?.launchConnection(
                        preset, from: capturedWindow, targetPane: nil,
                        targetSessionID: nil, inNewWindow: true, isPrivate: capturedPrivate)
                }))
    }
}

/// What the dialog holds while it is open, owned by the controller so each
/// showing starts empty.
@MainActor @Observable
final class RemoteConnectDraft {
    var mode: RemoteConnectMode = .ssh
    var fields = SSHTargetFields()
    var inNewWindow = false
    var isPaneChoice = false
    var target: RemoteConnectTarget = .newWindowOnly
    var problem: SSHTarget.Problem?
    var paneFiles: RemoteConnectPaneFiles?
    /// The room available below the parent window's toolbar, if attached.
    var sheetSize: CGSize?
    /// Bumped on reset, so the host field takes focus again.
    var generation = 0

    func reset(
        mode: RemoteConnectMode,
        paneFiles: RemoteConnectPaneFiles? = nil,
        target: RemoteConnectTarget = .newWindowOnly
    ) {
        self.mode = mode
        self.paneFiles = paneFiles
        self.target = target
        inNewWindow = false
        isPaneChoice = false
        fields = SSHTargetFields()
        problem = nil
        generation += 1
    }
}

/// The dialog's content: the shared form, with the Terminal / Files switch
/// and Cancel.
private struct RemoteConnectSheet: View {
    @Bindable var draft: RemoteConnectDraft
    let connect: (RemoteConnectMode, SSHTargetFields) -> SSHTarget.Problem?

    var body: some View {
        RemoteConnectForm(
            mode: draft.mode, modeSelection: draft.isPaneChoice ? nil : $draft.mode, fields: $draft.fields,
            paneFiles: draft.paneFiles, inNewWindow: draft.isPaneChoice ? nil : $draft.inNewWindow,
            target: draft.target,
            error: draft.problem.map(RemoteConnectForm.message),
            focusGeneration: draft.generation, sheetSize: draft.sheetSize,
            onCancel: { RemoteConnectController.shared.close() },
            onConnect: { draft.problem = connect(draft.mode, draft.fields) })
            .onChange(of: draft.fields) { draft.problem = nil }
            .frame(width: draft.sheetSize?.width ?? 520)
    }
}
