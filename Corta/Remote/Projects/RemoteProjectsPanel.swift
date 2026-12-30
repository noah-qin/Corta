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
import SwiftUI

extension AppDelegate {
    @objc func remoteProjects(_ sender: Any?) {
        let window = NSApp.keyWindow
        let owner = window?.windowController as? TerminalWindowController
        showRemoteProjects(for: owner?.workspaceID, scope: .init(window: window))
    }

    func showRemoteProjects(
        for id: UUID?, editing project: RemoteProject? = nil, scope: RemoteProjectsPanel.Scope = .regular
    ) {
        if let panel = projectPanels[scope] {
            if panel.attachedSheet == nil {
                panel.model.reopen(id, editing: project)
            }
            (panel.attachedSheet ?? panel).makeKeyAndOrderFront(nil)
            return
        }
        projectPanel(for: scope).present(id, editing: project)
    }

    /// A pending confirmation or an unsaved draft must never change context
    /// when Remote Projects is invoked from another window.
    func projectPanel(for scope: RemoteProjectsPanel.Scope) -> RemoteProjectsPanel {
        if let panel = projectPanels[scope] { return panel }
        let panel = RemoteProjectsPanel(model: RemoteProjectModel(coordinator: workspaces), scope: scope)
        panel.didClose = { [weak self, weak panel] in
            if self?.projectPanels[scope] === panel { self?.projectPanels[scope] = nil }
        }
        panel.model.open = { [weak self] action, project in
            switch action {
            case .ssh:
                self?.launchConnection(SSHDestination.preset(for: project.target), from: nil, inNewWindow: true,
                                       isPrivate: scope == .privateWindow)
            case .sftp: SFTPBrowserController.openProject(project, isPrivate: scope == .privateWindow)
            case .remove: break
            }
        }
        projectPanels[scope] = panel
        return panel
    }
}

/// A separate nonmodal window keeps project data out of tab restoration.
/// A connection and removal each have their own cancel-by-default sheet.
final class RemoteProjectsPanel: NSPanel, NSWindowDelegate {
    enum Scope: Hashable {
        case regular, privateWindow

        @MainActor init(window: NSWindow?) {
            let source = (window as? WorkspaceBrowser)?.host ?? window?.sheetParent ?? window
            if let panel = source as? RemoteProjectsPanel {
                self = panel.scope
            } else {
                let terminal = source?.windowController as? TerminalWindowController
                let files = source?.windowController as? SFTPBrowserController
                self = terminal?.isPrivate == true || files?.model.isPrivate == true ? .privateWindow : .regular
            }
        }
    }

    let scope: Scope
    let model: RemoteProjectModel
    var didClose: (() -> Void)?

    init(model: RemoteProjectModel, scope: Scope = .regular) {
        self.model = model
        self.scope = scope
        // Fit the collapsed destination form and local copy review above the
        // action bar. Expanded details and smaller windows can still scroll.
        let initialSize = NSSize(width: 540, height: 472)
        super.init(contentRect: NSRect(origin: .zero, size: initialSize),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = false
        identifier = .init("Corta.RemoteProjects")
        title = scope == .privateWindow
            ? L10n.text("privacy.tab") + " — " + L10n.text("project.title") : L10n.text("project.title")
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        let view = RemoteProjectsView(model: model, confirm: { [weak self] in self?.confirm($0) })
        let content = NSHostingController(rootView: view)
        content.sizingOptions = []
        contentViewController = content
        contentMinSize = NSSize(width: 430, height: 330)
        // Installing a hosting controller with automatic sizing disabled
        // can replace the original content rect with a zero-sized view.
        setContentSize(initialSize)
    }

    func present(_ id: UUID?, editing project: RemoteProject? = nil) {
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
                                               name: WorkspaceCoordinator.didChange, object: nil)
        model.load(prefer: id, editing: project)
        center()
        makeKeyAndOrderFront(nil)
    }

    @objc private func changed(_ note: Notification) {
        guard note.object as? WorkspaceCoordinator === model.coordinator else { return }
        model.layoutsChanged()
    }

    func confirm(_ operation: RemoteProjectModel.Operation) {
        guard isVisible, attachedSheet == nil, let proposal = model.propose(operation) else { return }
        let project = proposal.project
        let alert = NSAlert()
        let title: String
        switch operation {
        case .ssh:
            title = L10n.text("project.ssh")
            alert.informativeText = L10n.text("project.sshNote")
        case .sftp:
            title = L10n.text("project.sftp")
            alert.informativeText = L10n.text("project.sftpNote")
        case .remove:
            title = L10n.text("project.remove")
            alert.informativeText = L10n.text("project.removeNote")
        }
        alert.messageText = title
        let name = model.selected?.name ?? project.id.uuidString
        let details = [
            L10n.text("workspace.name") + "    " + name,
            L10n.text("ui.ssh.host") + "    " + project.target.displayName,
            L10n.text("project.folder") + "    " + project.directory,
        ].joined(separator: "\n")
        alert.accessoryView = WorkspaceAlert.list(details, label: title, height: 108)
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        let action = alert.addButton(withTitle: title)
        action.hasDestructiveAction = operation == .remove
        action.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.beginSheetModal(for: self) { [weak self] answer in
            guard let self else { return }
            if isVisible, answer == .alertSecondButtonReturn {
                model.approve(proposal)
            } else {
                model.cancel(proposal)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: WorkspaceCoordinator.didChange, object: nil)
        if let attachedSheet { endSheet(attachedSheet, returnCode: .cancel) }
        model.invalidate()
        didClose?()
        didClose = nil
    }
}
