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
        let owner = NSApp.keyWindow?.windowController as? TerminalWindowController
        showRemoteProjects(for: owner?.workspaceID)
    }

    func showRemoteProjects(for id: UUID?, editing project: RemoteProject? = nil) {
        if let panel = projectsPanel {
            if panel.attachedSheet == nil {
                if let project {
                    panel.model.select(project.id, editing: project)
                } else if panel.model.activity == nil, let id, id != panel.model.selection {
                    panel.model.select(id)
                }
            }
            (panel.attachedSheet ?? panel).makeKeyAndOrderFront(nil)
            return
        }
        let panel = RemoteProjectsPanel(model: RemoteProjectModel(coordinator: workspaces))
        panel.didClose = { [weak self, weak panel] in
            if self?.projectsPanel === panel { self?.projectsPanel = nil }
        }
        panel.model.open = { [weak self] action, project in
            switch action {
            case .ssh:
                self?.launchConnection(SSHDestination.preset(for: project.target), from: nil, inNewWindow: true)
            case .sftp: SFTPBrowserController.openProject(project)
            case .remove: break
            }
        }
        projectsPanel = panel
        panel.present(id, editing: project)
    }
}

/// A separate nonmodal window keeps project data out of tab restoration.
/// A connection and removal each have their own cancel-by-default sheet.
final class RemoteProjectsPanel: NSPanel, NSWindowDelegate {
    let model: RemoteProjectModel
    var didClose: (() -> Void)?

    init(model: RemoteProjectModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 590, height: 620),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = false
        identifier = .init("Corta.RemoteProjects")
        title = L10n.text("project.title")
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        let view = RemoteProjectsView(model: model, confirm: { [weak self] in self?.confirm($0) })
        let content = NSHostingController(rootView: view)
        content.sizingOptions = []
        contentViewController = content
        contentMinSize = NSSize(width: 430, height: 330)
        // Installing a hosting controller with automatic sizing disabled
        // can replace the original content rect with a zero-sized view.
        setContentSize(NSSize(width: 590, height: 620))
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
            guard let self, isVisible, answer == .alertSecondButtonReturn else { return }
            model.approve(proposal)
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
