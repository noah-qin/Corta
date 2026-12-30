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
    // MARK: - Connect

    /// A live connection navigates in place. During sign-in, replace
    /// only the listing request and leave authentication alone.
    @discardableResult
    func selectProject(_ project: RemoteProject) -> Bool {
        guard let host, project.target.key.utf8.elementsEqual(host.utf8), (try? project.checked()) != nil
        else { return false }
        startDirectory = nil
        projectSelection = project
        projectDirectory = project.directory
        if connectionState == .connected {
            navigate(to: project.directory)
        } else {
            directoryGeneration &+= 1
        }
        return true
    }

    /// Starts (or retries, after a failure) the connection. With no host
    /// yet, the typed one is adopted; an empty field is a no-op. The guard
    /// is the client, not the state: a fresh model with a known host
    /// *starts* in `.connecting` (so the window shows progress from its
    /// first frame), and `.failed` clears the client, which is what makes
    /// Retry work. A live or in-flight connection is returned to as-is —
    /// re-presenting an open window must not spawn a second session.
    /// `resumingAt`: Retry after a failure on the same connection, which
    /// goes back to the folder that was open, keeping Back and Forward.
    func connect(resumingAt resumePath: String? = nil) {
        guard client == nil else { return }
        // A problem with the fields is shown beside them, not as a failure.
        connectFailure = nil
        // `hostField` is consent only when the user submits it — a
        // presenter must not call this on a `.needsHost` model with a
        // prefilled suggestion (`SFTPBrowserController.present`).
        let name: String
        if let host {
            name = host
        } else {
            guard !fields.isEmpty else { return }
            switch fields.target {
            case .success(let target):
                host = target.key
                name = target.key
            case .failure(let problem):
                connectionState = .failed(message: RemoteConnectForm.message(problem))
                updateTitle()
                return
            }
        }
        // The check every other way to name a host passes (`SSHTarget`):
        // this field and a pane's OSC 7 report reached ssh's argv without it,
        // leaving ssh's own hostname rules as the only guard.
        guard SSHTarget(key: name) != nil else {
            // As `changeHost` leaves a name: released, and the title no
            // longer showing it.
            onHostAbandoned?(name)
            host = nil
            fill(from: name)
            connectionState = .failed(message: RemoteConnectForm.message(.host))
            updateTitle()
            return
        }
        guard shouldStartConnection?(name) != false else { return }
        bindStartDirectory(to: name)
        connectFailure = nil
        connectionState = .connecting
        listingError = nil
        updateTitle()
        connectionGeneration += 1
        let generation = connectionGeneration
        let client = makeClient(name) { [weak self] asking in
            await self?.ask(asking, host: name, generation: generation)
        }
        self.client = client
        transferQueue.client = client
        transferQueue.host = name
        transferQueue.onUploadFinished = { [weak self] directory in
            self?.cleanUploadedDropCopies()
            guard let self, generation == connectionGeneration else { return }
            uploadFinished(in: directory)
        }
        Task {
            await self.performConnect(client: client, host: name, generation: generation, resumePath: resumePath)
        }
    }

    private func bindStartDirectory(to name: String) {
        if startDirectory != nil {
            if let startHost, !startHost.utf8.elementsEqual(name.utf8) {
                startDirectory = nil
            } else {
                startHost = name
            }
        }
    }

    private func performConnect(
        client: any SFTPClient, host name: String, generation: Int, resumePath: String? = nil
    ) async {
        defer { if generation == connectionGeneration { connectDeadline?.cancel() } }
        guard generation == connectionGeneration else { return }
        guard await validateProject(client: client, host: name, generation: generation) else { return }
        do {
            armConnectDeadline(client: client, host: name, generation: generation)
            _ = try await client.connect()
            guard generation == connectionGeneration else { client.close(); return }
            try await openFirstDirectory(client: client, host: name, generation: generation, resumePath: resumePath)
            guard generation == connectionGeneration, connectionState == .connected else { return }
            onConnected?(name)
            await refreshVolume()
        } catch {
            guard generation == connectionGeneration else { return }
            connectionFailed(Self.sftpError(error), client: client, host: name)
        }
        updateTitle()
    }

    private func validateProject(client: any SFTPClient, host name: String, generation: Int) async -> Bool {
        if projectSelection != nil {
            let aliases = await projectAliases()
            guard generation == connectionGeneration else { return false }
            // Re-read after suspension: switching projects on the same host
            // updates `projectSelection` without bumping `connectionGeneration`.
            if var current = projectSelection {
                // Retry is a new connection too. If an alias vanished, do
                // not let ssh interpret its old spelling as a bare hostname.
                // A typed Host that is still in the config is an alias too.
                if aliases.contains(current.target.host) {
                    current = RemoteProject(
                        workspaceID: current.workspaceID, target: current.target,
                        directory: current.directory, usesAlias: true)
                    projectSelection = current
                }
                if current.usesAlias, !aliases.contains(current.target.host) {
                    let message = L10n.text("project.aliasUnavailable")
                    connectFailure = ConnectFailure(
                        symbol: "network.slash",
                        title: L10n.format("sftp.failure.unopened.title", current.target.displayName),
                        body: message, details: current.target.displayName)
                    failConnection(message, client: client, host: name)
                    updateTitle()
                    return false
                }
            }
        }
        return true
    }

    /// A different project may be chosen during the server request or
    /// background sorting. The new intent invalidates the directory and
    /// its rows, including a late path error from the first choice.
    private func openFirstDirectory(
        client: any SFTPClient, host name: String, generation: Int, resumePath: String?
    ) async throws {
        while generation == connectionGeneration && !Task.isCancelled {
            let request = directoryGeneration
            let opened: FirstListing
            do {
                opened = try await firstListing(
                    client: client, host: name, generation: generation, resumePath: resumePath)
            } catch {
                guard generation == connectionGeneration else { return }
                if request != directoryGeneration, case .server = Self.sftpError(error) { continue }
                throw error
            }
            guard generation == connectionGeneration else { return }
            guard request == directoryGeneration else { continue }
            connectDeadline?.cancel()
            await applyEntries(opened.listing) {
                if !opened.resumed {
                    backStack.removeAll()
                    forwardStack.removeAll()
                }
                currentPath = Self.normalized(path: opened.path)
                pathField = currentPath
                hasOpenedDirectory = true
                connectionState = .connected
            }
            if connectionState == .connected { return }
            // The listing arrived, so the connect deadline is already
            // cancelled. If sorting dropped the rows and no newer folder
            // replaced this request, fail instead of sitting in connecting.
            guard request != directoryGeneration else { throw SFTPError.cancelled }
        }
    }

    /// The folder a connection opens on, listed: back where the failure left
    /// the user when that folder is still there (`resumed`); else the pane's
    /// reported directory when there is one; otherwise the session's own
    /// starting directory, canonicalised by the server — never a guess at "~".
    private func firstListing(
        client: any SFTPClient, host name: String, generation: Int, resumePath: String?
    ) async throws -> FirstListing {
        if let projectDirectory {
            armConnectDeadline(client: client, host: name, generation: generation)
            let listing = try await client.listDirectory(path: projectDirectory)
            return FirstListing(path: projectDirectory, listing: listing, resumed: resumePath == projectDirectory)
        }
        if let resumePath {
            armConnectDeadline(client: client, host: name, generation: generation)
            do {
                let listing = try await client.listDirectory(path: resumePath)
                return FirstListing(path: resumePath, listing: listing, resumed: true)
            } catch {
                // Only the server saying no — gone, or no longer allowed —
                // means start somewhere else; a broken connection fails the
                // retry as any other connection failure does.
                guard generation == connectionGeneration, case .server = Self.sftpError(error) else { throw error }
            }
        }
        let path: String
        if let startDirectory {
            path = startDirectory
        } else {
            armConnectDeadline(client: client, host: name, generation: generation)
            path = try await client.realPath(path: ".")
        }
        guard generation == connectionGeneration else { throw SFTPError.cancelled }
        armConnectDeadline(client: client, host: name, generation: generation)
        return FirstListing(path: path, listing: try await client.listDirectory(path: path), resumed: false)
    }

    private struct FirstListing {
        let path: String
        let listing: [SFTPEntry]
        let resumed: Bool
    }

    /// Starts the time for one step of connecting, over again: a server that
    /// answers is not hung, and a listing's size is no reason to give up on it.
    private func armConnectDeadline(client: any SFTPClient, host name: String, generation: Int) {
        connectDeadline?.cancel()
        let timeout = connectTimeout
        let shown = SSHTarget.displayName(forKey: name)
        connectDeadline = Task { [weak self] in
            do {
                try await ConnectionDeadline.wait(timeout) { self?.isAskingHost(shown) ?? false }
            } catch { return }
            // Cancellation may arrive after wait's last sleep has returned.
            guard !Task.isCancelled, let self, generation == self.connectionGeneration else { return }
            // Past this, whatever the abandoned attempt comes back with is
            // nobody's: its generation is gone.
            self.connectionGeneration += 1
            self.connectionFailed(ConnectionDeadline.failure(after: timeout), client: client, host: name)
            self.updateTitle()
        }
    }

    /// Bounds one step after sign-in as well. A new navigation cancels its
    /// own timer along with the request; neither can retire a newer session.
    func directoryDeadline(client: any SFTPClient, directory: Int) -> Task<Void, Never> {
        let connection = connectionGeneration
        let timeout = connectTimeout
        let name = host ?? ""
        let shown = SSHTarget.displayName(forKey: name)
        return Task { [weak self] in
            do {
                try await ConnectionDeadline.wait(timeout) { self?.isAskingHost(shown) ?? false }
            } catch { return }
            guard !Task.isCancelled, let self, connection == self.connectionGeneration,
                directory == self.directoryGeneration
            else { return }
            self.lostConnection(.transport(.operationTimedOut), client: client)
        }
    }

    func lostConnection(_ error: SFTPError, client: any SFTPClient) {
        guard self.client === client, let host else { return }
        disconnect()
        connectionFailed(error, client: client, host: host)
        updateTitle()
    }

    private func connectionFailed(_ error: SFTPError, client: any SFTPClient, host name: String) {
        if let projectDirectory, case .server = error {
            connectFailure = ConnectFailure(
                symbol: "folder.badge.questionmark",
                title: L10n.format("project.pathFailure", SSHTarget.displayName(forKey: name)),
                body: L10n.format("project.checkPath", Self.peerText(projectDirectory)),
                details: Self.errorMessage(error, host: name))
        } else {
            connectFailure = Self.connectFailure(error, host: name)
        }
        failConnection(Self.errorMessage(error, host: name), client: client, host: name)
    }

    private func failConnection(_ message: String, client: any SFTPClient, host name: String) {
        connectionState = .failed(message: message)
        // Left in the fields, so the destination that failed can be
        // corrected.
        fill(from: name)
        if self.client === client {
            client.close()
            self.client = nil
        }
    }

    /// Closes the session and abandons every transfer. Called by the
    /// controller when the window closes.
    func disconnect() {
        preview?.disconnect()
        textPrompt = nil
        connectionGeneration += 1
        connectDeadline?.cancel()
        connectDeadline = nil
        loadTask?.cancel()
        loadTask = nil
        uploadRefresh?.cancel()
        uploadRefresh = nil
        dirtyDirectories.removeAll()
        loadingPath = nil
        selection.removeAll()
        resetFilter()
        receptionNotice = nil
        directoryGeneration += 1
        isLoading = false
        entryPreparation?.cancel()
        entryPreparation = nil
        entryGeneration &+= 1
        transferQueue.disconnect()
        client?.close()
        client = nil
    }

    func changeHost() {
        disconnect()
        projectSelection = nil
        projectDirectory = nil
        hasOpenedDirectory = false
        currentPath = "/"
        pathField = "/"
        backStack.removeAll()
        forwardStack.removeAll()
        if let host {
            fill(from: host)
            onHostAbandoned?(host)
        }
        host = nil
        connectFailure = nil
        connectionState = .needsHost
        updateTitle()
    }

    /// Connect again after a failure — under the name now in the field,
    /// which the user may have corrected.
    func retry() {
        guard isFailed else { return }
        let typed = fields
        // The key is part of it: a key chosen or cleared after a failure is
        // a different connection, even to the same place.
        if !typed.isEmpty, (try? typed.target.get())?.key != host {
            changeHost()
            fields = typed
            connect()
            return
        }
        // The same connection again: back to the folder that was open.
        connect(resumingAt: hasOpenedDirectory ? currentPath : nil)
    }

    /// A project can correct its folder as well as its host. Return to
    /// the form with the original selection. Do not start another channel.
    func editConnection() {
        guard isFailed else { return }
        if let projectSelection, let onEditProject { onEditProject(projectSelection) } else { cancelConnect() }
    }

    /// Cancel while connecting, or Edit after a failure: back to the host
    /// field, with the name that was tried left in it to correct. A hung
    /// host is never a window the user can only close.
    func cancelConnect() {
        guard connectionState == .connecting || isFailed else { return }
        changeHost()
    }

    /// A grant can outlive the window or finish after a retry. Check both
    /// sides of the suspension before touching this attempt's state.
    private func ask(_ asking: SSHAskpass.Asking, host name: String, generation: Int) async -> String? {
        guard generation == connectionGeneration, client != nil, !Task.isCancelled,
            let presentQuestion else { return nil }
        openQuestions += 1
        let reply = await presentQuestion(asking)
        guard generation == connectionGeneration else { return nil }
        openQuestions -= 1
        guard client != nil, !Task.isCancelled else { return nil }
        if reply == nil, asking.refusalEndsConnection {
            passwordRefused(host: name)
        }
        return reply
    }

    /// The password for this connection was refused: its ssh is being ended
    /// (`SSHAskpassBroker`), which is the user's cancel, not a failure.
    func passwordRefused(host refused: String) {
        guard connectionState == .connecting, host == refused else { return }
        cancelConnect()
    }

    /// The form's fields for a connection's key, to correct and retry.
    private func fill(from name: String) {
        fields = SSHTarget(key: name).map(SSHTargetFields.init) ?? SSHTargetFields(host: name)
    }

    var isFailed: Bool {
        if case .failed = connectionState { return true }
        return false
    }
}
