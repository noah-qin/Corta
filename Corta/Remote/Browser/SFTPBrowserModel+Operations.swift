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

import CortaSFTP
import Foundation

extension SFTPBrowserModel {
    // MARK: - Directory operations

    /// What the view's toolbar asks for; the model composes the prompt,
    /// the view renders it and hands the typed text back.
    func requestNewDirectory() {
        guard connectionState == .connected else { return }
        textPrompt = TextPrompt(
            action: .newDirectory,
            directory: currentPath, connection: connectionGeneration,
            title: L10n.text("sftp.newDirectory.title"),
            message: L10n.format("sftp.newDirectory.message", Self.peerText(currentPath)),
            initialText: "")
    }

    func requestRename(_ entry: Entry) {
        guard connectionState == .connected else { return }
        textPrompt = TextPrompt(
            action: .rename(entry),
            directory: currentPath, connection: connectionGeneration,
            title: L10n.text("sftp.rename.title"),
            message: L10n.format("sftp.rename.message", Self.peerText(entry.name)),
            initialText: entry.name)
    }

    nonisolated static func validPromptName(_ text: String) -> Bool {
        let name = text.trimmingCharacters(in: .whitespaces)
        return isPlainEntryName(name) && displayName(text) == text
    }

    /// A dismissed sheet can outlive its connection or a newer prompt.
    func commitTextPrompt(_ text: String, id: UUID) {
        guard let prompt = textPrompt, prompt.id == id else { return }
        textPrompt = nil
        guard Self.validPromptName(text) else {
            listingError = L10n.text("sftp.name.invalid")
            return
        }
        guard let client, let host, prompt.connection == connectionGeneration else { return }
        // Navigation may finish behind the sheet; act on the directory it named.
        let directory = prompt.directory
        let name = text.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                switch prompt.action {
                case .newDirectory:
                    try await client.makeDirectory(path: Self.joinPath(directory, name))
                case .rename(let entry):
                    try await client.rename(
                        from: Self.joinPath(directory, entry.name),
                        to: Self.joinPath(directory, name))
                }
                guard prompt.connection == connectionGeneration else { return }
                refresh()
            } catch {
                guard prompt.connection == connectionGeneration else { return }
                reportOperationError(Self.sftpError(error), client: client, host: host)
            }
        }
    }

    // MARK: - Delete

    func resetDeleteState(disconnected: Bool) {
        invalidateDelete()
        deleteFailures = []
        if disconnected { isDeleting = false }
    }

    /// A new request supersedes even a listing whose server ignores cancellation.
    func invalidateDelete() {
        deletePreparation?.cancel()
        deletePreparation = nil
        deleteConfirmation = nil
    }

    func cancelDelete(_ id: UUID) {
        if deleteConfirmation?.id == id { invalidateDelete() }
    }

    var canDeleteSelection: Bool { canRequestDelete(selectedEntries) }

    private func canRequestDelete(_ entries: [Entry]) -> Bool {
        connectionState == .connected && !isLoading && !isDeleting
            && client != nil && displayHost != nil && !entries.isEmpty && matchesListing(entries)
    }

    func requestDelete(_ entries: [Entry]) {
        invalidateDelete()
        guard canRequestDelete(entries), let client, let host = displayHost else { return }
        let directory = currentPath
        let connection = connectionGeneration
        let generation = directoryGeneration
        deletePreparation = Task {
            let multiple = entries.count > 1
            var lines: [String]
            if multiple {
                lines = [L10n.format("sftp.delete.message.multiple", entries.count, host), Self.peerText(directory)]
            } else {
                let path = Self.joinPath(directory, entries[0].name)
                lines = [L10n.format("sftp.delete.message.file", Self.peerText(path), host)]
            }
            if entries.contains(where: { $0.kind == .directory }) {
                lines.insert(L10n.text("sftp.delete.emptyOnly"), at: 1)
            }
            for entry in entries {
                guard !Task.isCancelled else { return }
                let name = multiple ? Self.peerText(entry.name) : ""
                guard entry.kind == .directory else {
                    if multiple { lines.append(name) }
                    continue
                }
                let path = Self.joinPath(directory, entry.name)
                guard let detail = await childCountMessage(path: path, client: client) else { return }
                lines.append(multiple ? "\(name) — \(detail)" : detail)
            }
            guard !Task.isCancelled, matchesListing(entries) else { return }
            deleteConfirmation = DeleteConfirmation(
                entries: entries, directory: directory, connection: connection, generation: generation,
                title: L10n.format("sftp.delete.title", host), message: lines.joined(separator: "\n"))
        }
    }

    /// READDIR may include either, both or neither dot entry. Even names
    /// that the table cannot display are still children of this directory.
    private func childCountMessage(path: String, client: any SFTPClient) async -> String? {
        do {
            let listing = try await client.listDirectory(path: path)
            guard !Task.isCancelled else { return nil }
            let count = listing.count { child in
                !child.filename.elementsEqual(".".utf8) && !child.filename.elementsEqual("..".utf8)
            }
            return L10n.format("sftp.delete.message.directory", count)
        } catch {
            guard !Task.isCancelled else { return nil }
            let failure = Self.sftpError(error)
            switch failure {
            case .transport, .protocolViolation:
                lostConnection(failure, client: client)
                return nil
            default:
                return L10n.text("sftp.delete.unknown")
            }
        }
    }

    /// Swift equates canonically equivalent names. The remote filesystem can
    /// distinguish their bytes, so compare the original names as well.
    private func matchesListing(_ targets: [Entry]) -> Bool {
        let names = Set(targets.map(\.id))
        let visible = visibleEntries(for: names)
        return names.count == targets.count && visible.count == targets.count
            && zip(visible, targets).allSatisfy { $0 == $1 && $0.name.utf8.elementsEqual($1.name.utf8) }
    }

    private func isCurrent(_ prompt: DeleteConfirmation) -> Bool {
        connectionState == .connected && prompt.connection == connectionGeneration
            && prompt.generation == directoryGeneration && currentPath.utf8.elementsEqual(prompt.directory.utf8)
    }

    /// SFTP v3 has no atomic remove-if-unchanged operation. Compare the
    /// attributes from the original row immediately before each removal.
    private func unchanged(_ entry: Entry, attributes: SFTPAttributes) -> Bool {
        let date = attributes.modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return entry.kind == Self.kind(ofPermissions: attributes.permissions)
            && entry.permissions == attributes.permissions.map(Self.permissionString)
            && entry.size == attributes.size && entry.modified == date
    }

    func confirmDelete(_ id: UUID) {
        guard let prompt = deleteConfirmation, prompt.id == id else { return }
        invalidateDelete()
        guard let client, let host, isCurrent(prompt), matchesListing(prompt.entries) else { return }
        isDeleting = true
        deleteFailures = []
        Task {
            defer { if prompt.connection == connectionGeneration { isDeleting = false } }
            await deleteConfirmedEntries(prompt, client: client, host: host)
        }
    }

    private func deleteConfirmedEntries(_ prompt: DeleteConfirmation, client: any SFTPClient, host: String) async {
        var failures: [String] = []
        for entry in prompt.entries {
            guard isCurrent(prompt) else { return }
            let path = Self.joinPath(prompt.directory, entry.name)
            do {
                // LSTAT checks the link itself. Never follow it or change
                // the operation to suit a replacement at the same path.
                let attributes = try await client.lstat(path: path)
                guard isCurrent(prompt) else { return }
                guard unchanged(entry, attributes: attributes) else {
                    failures.append(L10n.format("sftp.delete.changed", Self.peerText(path)))
                    continue
                }
                if entry.kind == .directory {
                    try await client.removeDirectory(path: path)
                } else {
                    try await client.remove(path: path)
                }
            } catch {
                guard isCurrent(prompt) else { return }
                let failure = Self.sftpError(error)
                switch failure {
                case .transport, .protocolViolation:
                    lostConnection(failure, client: client)
                    return
                default:
                    failures.append(Self.peerText(path) + " — " + Self.errorMessage(failure, host: host))
                }
            }
        }
        guard isCurrent(prompt) else { return }
        refresh()
        deleteFailures = failures
    }

    private func reportOperationError(_ error: SFTPError, client: any SFTPClient, host: String) {
        switch error {
        case .transport, .protocolViolation:
            lostConnection(error, client: client)
        default:
            listingError = Self.errorMessage(error, host: host)
        }
    }

    // MARK: - Transfers: entry points

    /// Upload via the injected file picker; a cancelled panel starts
    /// nothing.
    func requestUpload() {
        guard connectionState == .connected, let pickUploadFiles else { return }
        let directory = currentPath
        let connection = connectionGeneration
        Task {
            let urls = await pickUploadFiles()
            guard connection == connectionGeneration else { return }
            upload(urls, into: directory)
        }
    }

    /// Uploads local files and folders into `directory` (the current one by
    /// default) — the picker's answer, or what was dropped on the listing or
    /// on a folder row. Only file URLs are taken; a dropped link or text
    /// is not a file. Returns whether anything was queued.
    @discardableResult
    func upload(_ urls: [URL], into directory: String? = nil) -> Bool {
        guard connectionState == .connected else { return false }
        let target = directory ?? currentPath
        var queued = false
        for url in urls where url.isFileURL {
            let name = url.lastPathComponent
            guard Self.isPlainEntryName(name) else { continue }
            // Whether it is a folder is the queue's first question: it may be
            // on a volume that does not answer (`SFTPLocalChecks`).
            transferQueue.enqueue(
                SFTPTransferQueue.Plan(
                    isUpload: true,
                    remotePath: Self.joinPath(target, name),
                    localURL: url))
            queued = true
        }
        return queued
    }

    /// Download via the injected destination picker (save panel for one
    /// file, directory chooser for several or for any directory). A chosen
    /// directory is a directory transfer: the whole tree, one atomic file
    /// at a time, into `<destination>/<name>`. Symbolic links are neither
    /// followed nor recreated; the engine reports them skipped.
    func requestDownload() {
        guard connectionState == .connected, let pickDownloadDestination else { return }
        let chosen = selectedEntries.filter { $0.kind == .file || $0.kind == .directory }
        guard !chosen.isEmpty else { return }
        // Where the chosen entries are, before the picker lets the listing move.
        let directory = currentPath
        let connection = connectionGeneration
        Task {
            guard let destination = await pickDownloadDestination(chosen),
                connection == connectionGeneration else { return }
            for entry in chosen {
                let local: URL
                switch destination {
                case .file(let url):
                    local = url
                case .directory(let directory):
                    // `applyEntries` already refused anything but a plain
                    // component; asserted again at the one place the name
                    // becomes a local path.
                    guard Self.isPlainEntryName(entry.name) else { continue }
                    local = directory.appendingPathComponent(Self.localFileName(entry.name))
                }
                transferQueue.enqueue(
                    SFTPTransferQueue.Plan(
                        isUpload: false, isDirectory: entry.kind == .directory,
                        remotePath: Self.joinPath(directory, entry.name),
                        localURL: local,
                        sourceSize: entry.kind == .directory ? nil : entry.size,
                        sourceModified: entry.modified))
            }
        }
    }

    var selectedEntries: [Entry] { visibleEntries(for: selection) }

    /// Both the toolbar and the row menu can receive IDs from the old
    /// table while the background pass is still preparing its replacement.
    func visibleEntries(for ids: Set<Entry.ID>) -> [Entry] {
        guard !ids.isEmpty, appliedFilter == filterText else { return [] }
        return listedEntries.filter { ids.contains($0.id) && (showsHiddenFiles || !$0.isHidden) }
    }

    /// Whether Download has anything it can act on: files and directories
    /// both; a symbolic link or special file is not, since neither
    /// following it nor recreating it is what a download means.
    var canDownloadSelection: Bool {
        selectedEntries.contains { $0.kind == .file || $0.kind == .directory }
    }

    /// Edit acts on exactly one plain file. A symlink is excluded on
    /// purpose: whether the copy should track the link or its target is a
    /// question the UI has no answer for yet, so it does not pretend.
    var canEditSelection: Bool {
        !isPrivate && selectedEntries.count == 1 && selectedEntries.first?.kind == .file
    }

    /// The Edit button. The coordinator call itself is the controller's
    /// wiring (`onEditFile`); errors come back through `listingError`.
    func requestEdit() {
        guard canEditSelection, let entry = selectedEntries.first else { return }
        onEditFile?(entry)
    }

    func resolveConflict(_ promptID: UUID, choice: ConflictChoice) {
        transferQueue.resolveConflict(promptID, choice: choice)
    }

    func cancelTransfer(_ id: UUID) { transferQueue.cancelTransfer(id) }
    func retryTransfer(_ id: UUID) { transferQueue.retryTransfer(id) }
}
