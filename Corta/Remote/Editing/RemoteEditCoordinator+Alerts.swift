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
import Foundation

extension RemoteEditCoordinator.RemoteEditPresenter {
    /// The production presenter: one alert per prompt, acting directly on
    /// the coordinator. Alerts are app-modal (`runModal`) because the
    /// change being asked about belongs to no particular window — the
    /// editor that made it is another application entirely.
    @MainActor
    static func alerter(coordinator: RemoteEditCoordinator) -> Self {
        Self(
            promptUpload: { [weak coordinator] pending in
                promptToUpload(pending, coordinator: coordinator)
            },
            promptConflict: { [weak coordinator] conflict in
                runConflictAlert(conflict, coordinator: coordinator)
            },
            showError: { message in
                let alert = NSAlert()
                alert.messageText = message
                alert.alertStyle = .warning
                alert.runModal()
            },
            confirmConnection: { host, remotePath in
                let alert = NSAlert()
                alert.messageText = L10n.format("remoteEdit.connect.title", host)
                alert.informativeText = L10n.format(
                    "remoteEdit.connect.message", SFTPBrowserModel.peerText(remotePath), host)
                alert.addButton(withTitle: L10n.text("sftp.host.connect"))
                alert.addButton(withTitle: L10n.text("common.cancel"))
                return alert.runModal() == .alertFirstButtonReturn
            },
            showEditorProblem: { problem in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L10n.text("remoteEdit.editorNeeded.title")
                alert.informativeText = problem.message
                alert.addButton(withTitle: L10n.text("failure.button.settings"))
                alert.addButton(withTitle: L10n.text("common.cancel"))
                if alert.runModal() == .alertFirstButtonReturn {
                    SettingsWindowController.shared.open(.terminal)
                }
            })
    }

    @MainActor
    private static func promptToUpload(
        _ pending: RemoteEditCoordinator.PendingUpload, coordinator: RemoteEditCoordinator?
    ) {
        decideUpload(pending, coordinator: coordinator, productionLabel: productionLabel) { protection in
            uploadAlert(pending, protected: protection).runModal()
        }
    }

    @MainActor
    static func decideUpload(
        _ pending: RemoteEditCoordinator.PendingUpload, coordinator: RemoteEditCoordinator?,
        productionLabel: (String) -> String?, answer: (String?) -> NSApplication.ModalResponse
    ) {
        guard let coordinator else { return }
        while coordinator.pendingUploads.contains(pending) {
            let shown = productionLabel(pending.copy.host)
            guard answer(shown) == .alertFirstButtonReturn else {
                coordinator.dismissUpload(pending)
                return
            }
            // An approval for the previous policy is neither consent for
            // the new one nor a decision to dismiss this edit.
            guard shown == productionLabel(pending.copy.host) else { continue }
            coordinator.upload(pending)
            return
        }
    }

    @MainActor
    static func uploadAlert(_ pending: RemoteEditCoordinator.PendingUpload, protected: String?) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.text("remoteEdit.changed.title")
        alert.informativeText = L10n.format(
            "remoteEdit.changed.message", SFTPBrowserModel.peerText(pending.copy.remotePath),
            SSHTarget.displayName(forKey: pending.copy.host))
        let upload = alert.addButton(withTitle: L10n.text("remoteEdit.upload"))
        let dismiss = alert.addButton(withTitle: L10n.text("remoteEdit.dismiss"))
        if let protected {
            alert.alertStyle = .warning
            alert.messageText = protected
            upload.hasDestructiveAction = true
            alert.requireExplicitChoice(cancel: dismiss)
        } else {
            // AppKit does not infer Escape from the localized “Not Now” title.
            dismiss.keyEquivalent = "\u{1B}"
        }
        return alert
    }

    @MainActor
    private static func productionLabel(_ host: String) -> String? {
        let rules = ConfigurationStore.shared.configuration.serverEnvironments
        return rules.destination(.connected(target: host, directory: nil)).uploadChallenge
    }

    /// The conflict alert: upload anyway, download again (not for a deleted
    /// remote file), save the local copy elsewhere, or leave it.
    @MainActor
    private static func runConflictAlert(
        _ conflict: RemoteEditCoordinator.UploadConflict, coordinator: RemoteEditCoordinator?
    ) {
        decideConflict(conflict, coordinator: coordinator, productionLabel: productionLabel) { protection in
            conflictAlert(conflict, protected: protection).runModal()
        } save: {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = SFTPBrowserModel.localFileName(
                (conflict.copy.remotePath as NSString).lastPathComponent)
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    @MainActor
    static func decideConflict(
        _ conflict: RemoteEditCoordinator.UploadConflict, coordinator: RemoteEditCoordinator?,
        productionLabel: (String) -> String?, answer: (String?) -> NSApplication.ModalResponse, save: () -> URL?
    ) {
        guard let coordinator else { return }
        while coordinator.pendingConflicts.contains(conflict) {
            let shown = productionLabel(conflict.copy.host)
            let choice: RemoteEditCoordinator.ConflictChoice
            switch answer(shown) {
            case .alertFirstButtonReturn:
                guard shown == productionLabel(conflict.copy.host) else { continue }
                choice = .uploadAnyway
            case .alertSecondButtonReturn:
                choice = .redownload
            case .alertThirdButtonReturn:
                // Cancelling the destination picker returns to the same
                // conflict. Only Cancel in the conflict itself dismisses it.
                guard let url = save() else { continue }
                choice = .saveCopyElsewhere(url)
            default:
                choice = .dismiss
            }
            guard coordinator.pendingConflicts.contains(conflict) else { return }
            coordinator.resolveConflict(conflict.id, choice: choice)
            return
        }
    }

    @MainActor
    private static func conflictAlert(
        _ conflict: RemoteEditCoordinator.UploadConflict, protected: String?
    ) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.text("remoteEdit.conflict.title")
        let host = SSHTarget.displayName(forKey: conflict.copy.host)
        alert.informativeText =
            conflict.remoteDeleted
            ? L10n.format(
                "remoteEdit.conflict.deletedMessage",
                SFTPBrowserModel.peerText(conflict.copy.remotePath), host,
                conflict.atDownloadDescription)
            : L10n.format(
                "remoteEdit.conflict.message",
                SFTPBrowserModel.peerText(conflict.copy.remotePath), host,
                conflict.atDownloadDescription, conflict.remoteDescription)
        if let protected {
            alert.alertStyle = .warning
            alert.messageText = protected + " · " + alert.messageText
        }
        let upload = alert.addButton(withTitle: L10n.text("remoteEdit.conflict.uploadAnyway"))
        upload.hasDestructiveAction = true
        let redownload = alert.addButton(
            withTitle: L10n.text("remoteEdit.conflict.redownload"))
        redownload.isEnabled = !conflict.remoteDeleted
        alert.addButton(withTitle: L10n.text("remoteEdit.conflict.saveCopy"))
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.requireExplicitChoice(cancel: cancel)
        return alert
    }

}

extension RemoteEditCoordinator.EditorCommandProblem {
    /// What the message says: the setting's name as the user sees it, and
    /// the executable when the command has one, so a wrong path is visible
    /// without opening Settings first.
    var message: String {
        switch self {
        case .notSet: L10n.text("remoteEdit.editorNeeded.notSet")
        case .missing(let executable): L10n.format("remoteEdit.editorNeeded.missing", executable)
        case .notAbsolute(let executable): L10n.format("remoteEdit.editorNeeded.notAbsolute", executable)
        }
    }
}

extension RemoteEditCoordinator {
    /// Why the configured `open-file-command` cannot launch a copy. Checked
    /// before any connection is made, so a first Edit with no editor
    /// configured downloads nothing and asks no connection question.
    nonisolated enum EditorCommandProblem: Equatable {
        /// The setting is empty.
        case notSet
        /// The template's first word is not an absolute path, so it would
        /// resolve through a `PATH` Corta does not control.
        case notAbsolute(String)
        /// The absolute executable the template names does not exist or is
        /// not an executable file.
        case missing(String)
    }

    /// Why `command` cannot launch a copy of a remote file, or nil when it
    /// can. Empty is "not set"; a first word that is not absolute would
    /// resolve through the shell's `PATH`; an absolute first word must name
    /// an executable file. Only the template and the file system are read,
    /// so tests drive all three cases.
    static func editorCommandProblem(for command: String) -> EditorCommandProblem? {
        guard let executable = command.split(whereSeparator: \.isWhitespace).first.map(String.init)
        else { return .notSet }
        guard executable.hasPrefix("/") else { return .notAbsolute(executable) }
        // `isExecutableFile` is also true for a searchable directory such as an
        // `.app` bundle, which `Process` cannot run: only a regular file counts.
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: executable, isDirectory: &isDirectory),
            !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: executable)
        else { return .missing(executable) }
        return nil
    }

    /// The configured editor's problem, or nil when it can launch a copy.
    func configuredEditorProblem() -> EditorCommandProblem? {
        Self.editorCommandProblem(for: openFileCommand())
    }
}
