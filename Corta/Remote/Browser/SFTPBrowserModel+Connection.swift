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
        connectFailure = nil
        connectionState = .connecting
        listingError = nil
        updateTitle()
        let client = makeClient(name)
        self.client = client
        transferQueue.client = client
        transferQueue.host = name
        connectionGeneration += 1
        let generation = connectionGeneration
        transferQueue.onUploadFinished = { [weak self] directory in
            self?.cleanUploadedDropCopies()
            guard let self, generation == connectionGeneration else { return }
            uploadFinished(in: directory)
        }
        Task {
            await self.performConnect(client: client, host: name, generation: generation, resumePath: resumePath)
        }
    }

    private func performConnect(
        client: any SFTPClient, host name: String, generation: Int, resumePath: String? = nil
    ) async {
        defer { if generation == connectionGeneration { connectDeadline?.cancel() } }
        do {
            armConnectDeadline(client: client, host: name, generation: generation)
            _ = try await client.connect()
            let opened = try await firstListing(
                client: client, host: name, generation: generation, resumePath: resumePath)
            let (path, listing) = (opened.path, opened.listing)
            guard generation == connectionGeneration else {
                client.close()
                return
            }
            connectDeadline?.cancel()
            let keepsHistory = opened.resumed
            await applyEntries(listing) {
                // Publish the directory and its rows together.
                if !keepsHistory {
                    backStack.removeAll()
                    forwardStack.removeAll()
                }
                currentPath = Self.normalized(path: path)
                pathField = currentPath
                connectionState = .connected
            }
            guard generation == connectionGeneration else { return }
            onConnected?(name)
            await refreshVolume()
        } catch {
            guard generation == connectionGeneration else { return }
            connectionFailed(Self.sftpError(error), client: client, host: name)
        }
        updateTitle()
    }

    /// The folder a connection opens on, listed: back where the failure left
    /// the user when that folder is still there (`resumed`); else the pane's
    /// reported directory when there is one; otherwise the session's own
    /// starting directory, canonicalised by the server — never a guess at "~".
    private func firstListing(
        client: any SFTPClient, host name: String, generation: Int, resumePath: String?
    ) async throws -> FirstListing {
        if let resumePath {
            armConnectDeadline(client: client, host: name, generation: generation)
            do {
                let listing = try await client.listDirectory(path: resumePath)
                return FirstListing(path: resumePath, listing: listing, resumed: true)
            } catch {
                // Only the server saying no — gone, or no longer allowed —
                // means start somewhere else; a broken connection fails the
                // retry as any other connection failure does.
                guard case .server = Self.sftpError(error) else { throw error }
            }
        }
        let path: String
        if let startDirectory {
            path = startDirectory
        } else {
            armConnectDeadline(client: client, host: name, generation: generation)
            path = try await client.realPath(path: ".")
        }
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
        connectFailure = Self.connectFailure(error, host: name)
        connectionState = .failed(message: Self.errorMessage(error, host: name))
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
        connect(resumingAt: currentPath.isEmpty ? nil : currentPath)
    }

    /// Cancel while connecting, or Edit after a failure: back to the host
    /// field, with the name that was tried left in it to correct. A hung
    /// host is never a window the user can only close.
    func cancelConnect() {
        guard connectionState == .connecting || isFailed else { return }
        changeHost()
    }

    /// The password for this connection was refused: its ssh is being ended
    /// (`SSHAskpassBroker`), which is the user's cancel, not a failure.
    func passwordRefused(host refused: String) {
        guard connectionState == .connecting, let host,
            SSHTarget.displayName(forKey: host) == refused
        else { return }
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
