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

import Foundation
import Synchronization

/// The seam between the SFTP engine and the app's browser/transfer
/// UI.
///
/// `SFTPSession` and `SFTPTransferEngine` are concrete classes: the engine's
/// own tests drive them through `SFTPChannelTransport` (a fake server on the
/// other end of an in-memory pipe), which is the right seam for protocol
/// work. The app layer needs a different one — its models orchestrate
/// connect/list/transfer and must be testable with no ssh, no network and
/// no in-memory wire protocol at all. `SFTPClient` is that seam: the exact
/// surface `SFTPBrowserModel` consumes, at the granularity the UI thinks in
/// (a directory listing, a transfer), so a fake answers in those terms
/// rather than by speaking SFTPv3.
///
/// `SFTPConnection` is the real implementation: one host, one session, one
/// transfer engine, and the reconnect closure the engine requires — which
/// only this layer can supply, because re-running ssh (and its
/// authentication) is a spawn, and spawning belongs here.
public protocol SFTPClient: AnyObject, Sendable {
    /// Spawns the channel and completes the INIT/VERSION handshake.
    /// A second call on a live connection answers from the first.
    @discardableResult
    func connect() async throws(SFTPError) -> SFTPServerCapabilities

    /// REALPATH (§8.9), decoded lossily — for display and navigation only;
    /// the canonical-bytes form stays on the session for anything the wire
    /// cares about.
    func realPath(path: String) async throws(SFTPError) -> String

    /// The whole directory: READDIR batches until EOF, `.` and `..`
    /// included exactly as the server sent them (filtering is a display
    /// decision).
    func listDirectory(path: String) async throws(SFTPError) -> [SFTPEntry]

    func makeDirectory(path: String) async throws(SFTPError)
    /// A file, never a directory.
    func remove(path: String) async throws(SFTPError)
    /// A directory, which the server requires to be empty.
    func removeDirectory(path: String) async throws(SFTPError)
    /// Version 3 semantics: fails when the destination exists.
    func rename(from oldPath: String, to newPath: String) async throws(SFTPError)
    /// LSTAT: does not follow symbolic links.
    func lstat(path: String) async throws(SFTPError) -> SFTPAttributes

    /// Filesystem capacity, or `nil` when the server does not support
    /// `statvfs@openssh.com` — reported unavailable, never guessed.
    func volumeInfo(path: String) async throws(SFTPError) -> SFTPVolumeInfo?

    /// One atomic transfer each way — see `SFTPTransferEngine` for what the
    /// partial file, the conflict policy and the progress callback mean.
    /// Cancellation is `Task` cancellation of the awaiting call.
    @discardableResult
    func download(
        remotePath: String, to localDestination: URL,
        policy: SFTPTransferEngine.ConflictPolicy,
        partialDisposition: SFTPTransferEngine.PartialDisposition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt

    @discardableResult
    func upload(
        from localSource: URL, to remotePath: String,
        policy: SFTPTransferEngine.ConflictPolicy,
        partialDisposition: SFTPTransferEngine.PartialDisposition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt

    /// Only a client able to verify the target at commit may upload a managed edit.
    @discardableResult
    func uploadEdit(
        from snapshot: URL, to remotePath: String, expecting condition: SFTPTransferEngine.EditCondition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt

    /// Whole trees, with bounded concurrent atomic file transfers — see
    /// `SFTPTransferEngine.downloadDirectory`/`uploadDirectory` for what
    /// merges, what is skipped and how the policy applies per file.
    @discardableResult
    func downloadDirectory(
        remotePath: String, to localDirectory: URL,
        policy: SFTPTransferEngine.ConflictPolicy,
        progress: SFTPTransferEngine.DirectoryProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.DirectoryTransferReceipt

    @discardableResult
    func uploadDirectory(
        from localDirectory: URL, to remotePath: String,
        policy: SFTPTransferEngine.ConflictPolicy,
        progress: SFTPTransferEngine.DirectoryProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.DirectoryTransferReceipt

    /// Ends the session and the channel behind it. Idempotent.
    func close()
}

extension SFTPClient {
    @discardableResult
    public func uploadEdit(
        from snapshot: URL, to remotePath: String, expecting condition: SFTPTransferEngine.EditCondition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt {
        throw .server(SFTPStatus(code: .operationUnsupported))
    }
}

/// The real `SFTPClient`: `ssh -s -- <host> sftp` behind a session behind a
/// transfer engine, carrying the reconnect the engine's retry policy needs.
///
/// One refinement over the raw engine: a `.transport(.connectionLost)` that
/// surfaces *after* the ssh child has exited is reclassified through
/// `SFTPTransportError.classify(exit:diagnostics:)` before the caller sees
/// it. The channel's reader deliberately never does this — mid-stream it
/// cannot distinguish "the server hung up" from "ssh died" — but once a
/// failure has been delivered, the exit status is a fact, and "Permission
/// denied (publickey)" deserves to reach the user as an authentication
/// failure rather than as a lost connection.
public final class SFTPConnection: SFTPClient, @unchecked Sendable {
    public let host: String
    private let sshExecutable: String

    private struct State {
        /// The channel the engine's *current* session runs over — the
        /// reconnect closure keeps this pointed at the live one, so error
        /// reclassification reads the right child's diagnostics.
        var channel: SFTPSubprocessChannel?
        var engine: SFTPTransferEngine?
        var capabilities: SFTPServerCapabilities?
        var connecting = false
        var closed = false
        var pendingSession: SFTPSession?
    }

    private let state = Mutex(State())

    /// `arguments`, when given, replaces the `ssh -s -- <host> sftp` argv
    /// outright. The app passes `SFTPSubprocessChannel.arguments(host:options:)`
    /// with a destination's user, port and key; `SFTPRealServerTests` passes
    /// `/usr/libexec/sftp-server -d <dir>`'s, to stand it in for ssh.
    private let arguments: [String]?
    /// The ssh child's environment — see `SFTPSubprocessChannel.spawn`.
    private let environment: [String: String]
    /// Told each ssh's pid while it is still suspended, before it can have
    /// asked anything: the app's askpass answers only its descendants.
    private let onSpawn: (@Sendable (pid_t) -> Void)?

    /// For the transfer engine each session gets (`quarantinesDownloads`).
    private let engineConfiguration: SFTPTransferEngine.Configuration

    public init(
        host: String, sshExecutable: String = SFTPSubprocessChannel.defaultSSHPath,
        arguments: [String]? = nil, environment: [String: String],
        engineConfiguration: SFTPTransferEngine.Configuration = .init(),
        onSpawn: (@Sendable (pid_t) -> Void)? = nil
    ) {
        self.engineConfiguration = engineConfiguration
        self.onSpawn = onSpawn
        self.host = host
        self.sshExecutable = sshExecutable
        self.arguments = arguments
        self.environment = environment
    }

    /// The server's capabilities, from its VERSION answer; `nil` until
    /// `connect()` completes.
    var capabilities: SFTPServerCapabilities? {
        state.withLock { $0.capabilities }
    }

    @discardableResult
    public func connect() async throws(SFTPError) -> SFTPServerCapabilities {
        let admission = state.withLock { state -> Result<SFTPServerCapabilities?, SFTPError> in
            if state.closed { return .failure(.cancelled) }
            if let existing = state.capabilities { return .success(existing) }
            guard !state.connecting else {
                return .failure(.protocolViolation("connect() already in progress"))
            }
            state.connecting = true
            return .success(nil)
        }
        if let existing = try admission.get() { return existing }
        defer { state.withLock { $0.connecting = false } }
        let (channel, session) = try await openSession()
        let reconnect: SFTPTransferEngine.ReconnectHandler = { [weak self] in
            // The engine calls this between attempts, after a transport
            // failure: a fresh ssh, a fresh session, and the connection's
            // channel pointer moved to the live child.
            guard let self else { throw SFTPError.cancelled }
            let (channel, session) = try await self.openSession()
            let installed = self.state.withLock { state in
                guard !state.closed else { return false }
                state.channel = channel
                return true
            }
            guard installed else { session.close(); throw SFTPError.cancelled }
            return session
        }
        let engine = SFTPTransferEngine(
            session: session, reconnect: reconnect, configuration: engineConfiguration)
        // connect() inside openSession() already stored the capabilities.
        guard let capabilities = session.capabilities else {
            throw SFTPError.protocolViolation("connected session reported no capabilities")
        }
        let installed = state.withLock { state in
            guard !state.closed else { return false }
            state.channel = channel
            state.engine = engine
            state.capabilities = capabilities
            return true
        }
        guard installed else { session.close(); throw .cancelled }
        return capabilities
    }

    /// Spawns a fresh channel and connects a session over it. A failed
    /// connect closes the session — which kills and reaps the ssh child —
    /// so a refused connection never lingers, and the failure is
    /// reclassified from the child's exit before it propagates.
    private func openSession() async throws(SFTPError) -> (SFTPSubprocessChannel, SFTPSession) {
        let channel: SFTPSubprocessChannel
        do {
            channel = try SFTPSubprocessChannel.spawn(
                host: host, executable: sshExecutable, arguments: arguments,
                environment: environment, beforeStart: onSpawn)
        } catch {
            throw .transport(error)
        }
        let session = SFTPSession(transport: channel)
        let admitted = state.withLock { state in
            guard !state.closed else { return false }
            state.pendingSession = session
            return true
        }
        guard admitted else { session.close(); throw .cancelled }
        defer {
            state.withLock { state in
                if state.pendingSession === session { state.pendingSession = nil }
            }
        }
        do {
            _ = try await session.connect()
        } catch {
            session.close()
            // *This* channel, by hand: the connection's pointer is moved to
            // a child only once its session is up, so on the first connect
            // there is nothing in `state` yet and `classified(_:)` alone
            // would hand back the bare `.connectionLost`. A refused password
            // or an unaccepted host key would then read "The connection was
            // lost" in the browser instead of saying which it was.
            throw await classified(error, over: channel)
        }
        return (channel, session)
    }

    public func realPath(path: String) async throws(SFTPError) -> String {
        try await classify {
            String(decoding: try await engine().session.realPath(path: path), as: UTF8.self)
        }
    }

    public func listDirectory(path: String) async throws(SFTPError) -> [SFTPEntry] {
        try await classify { try await engine().listDirectory(path: path) }
    }

    public func makeDirectory(path: String) async throws(SFTPError) {
        try await classify { try await engine().makeDirectory(path: path) }
    }

    public func remove(path: String) async throws(SFTPError) {
        try await classify { try await engine().remove(path: path) }
    }

    public func removeDirectory(path: String) async throws(SFTPError) {
        try await classify { try await engine().removeDirectory(path: path) }
    }

    public func rename(from oldPath: String, to newPath: String) async throws(SFTPError) {
        try await classify { try await engine().rename(from: oldPath, to: newPath) }
    }

    public func lstat(path: String) async throws(SFTPError) -> SFTPAttributes {
        try await classify { try await engine().lstat(path: path) }
    }

    public func volumeInfo(path: String) async throws(SFTPError) -> SFTPVolumeInfo? {
        try await classify { try await engine().volumeInfo(path: path) }
    }

    @discardableResult
    public func download(
        remotePath: String, to localDestination: URL,
        policy: SFTPTransferEngine.ConflictPolicy,
        partialDisposition: SFTPTransferEngine.PartialDisposition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt {
        try await classify {
            try await engine().download(
                remotePath: remotePath, to: localDestination, policy: policy,
                partialDisposition: partialDisposition, progress: progress)
        }
    }

    @discardableResult
    public func upload(
        from localSource: URL, to remotePath: String,
        policy: SFTPTransferEngine.ConflictPolicy,
        partialDisposition: SFTPTransferEngine.PartialDisposition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt {
        try await classify {
            try await engine().upload(
                from: localSource, to: remotePath, policy: policy,
                partialDisposition: partialDisposition, progress: progress)
        }
    }

    @discardableResult
    public func downloadDirectory(
        remotePath: String, to localDirectory: URL,
        policy: SFTPTransferEngine.ConflictPolicy,
        progress: SFTPTransferEngine.DirectoryProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.DirectoryTransferReceipt {
        try await classify {
            try await engine().downloadDirectory(
                remotePath: remotePath, to: localDirectory, policy: policy, progress: progress)
        }
    }

    @discardableResult
    public func uploadEdit(
        from snapshot: URL, to remotePath: String, expecting condition: SFTPTransferEngine.EditCondition,
        progress: SFTPTransferEngine.ProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.SFTPTransferReceipt {
        try await classify {
            try await engine().uploadEdit(from: snapshot, to: remotePath, expecting: condition, progress: progress)
        }
    }

    @discardableResult
    public func uploadDirectory(
        from localDirectory: URL, to remotePath: String,
        policy: SFTPTransferEngine.ConflictPolicy,
        progress: SFTPTransferEngine.DirectoryProgressHandler?
    ) async throws(SFTPError) -> SFTPTransferEngine.DirectoryTransferReceipt {
        try await classify {
            try await engine().uploadDirectory(
                from: localDirectory, to: remotePath, policy: policy, progress: progress)
        }
    }

    public func close() {
        let drained = state.withLock { state -> State in
            defer {
                state.channel = nil
                state.engine = nil
                state.capabilities = nil
                state.pendingSession = nil
                state.closed = true
            }
            return state
        }
        // The engine's session may be a reconnect-installed replacement
        // whose channel this object never held; closing it covers that
        // case, and closing the tracked channel covers the rest. Both are
        // idempotent.
        drained.pendingSession?.close()
        drained.engine?.session.close()
        drained.channel?.close()
    }

    deinit {
        close()
    }

    private func engine() throws(SFTPError) -> SFTPTransferEngine {
        guard let engine = state.withLock({ $0.engine }) else {
            throw .protocolViolation("SFTPConnection used before connect()")
        }
        return engine
    }

    /// Runs one engine call, reclassifying a lost connection from the
    /// child's exit. The closure is untyped-throws because this toolchain
    /// does not infer typed throws into closure arguments; anything that
    /// is not already an `SFTPError` is a bug in the engine, reported as a
    /// violation rather than silently relabelled.
    private func classify<T>(
        _ body: () async throws -> T
    ) async throws(SFTPError) -> T {
        do {
            return try await body()
        } catch let error as SFTPError {
            throw await classified(error)
        } catch {
            throw .protocolViolation("\(error)")
        }
    }

    /// A lost connection over a dead ssh child is really whatever the
    /// child's exit said — authentication, reachability, an ssh-level
    /// failure — so the UI's wording can name the actual class.
    private func classified(
        _ error: SFTPError, over channel: SFTPSubprocessChannel? = nil
    ) async -> SFTPError {
        guard case .transport(.connectionLost) = error,
            let channel = channel ?? state.withLock({ $0.channel }),
            let exit = await channel.awaitExit()
        else { return error }
        return .transport(SFTPTransportError.classify(exit: exit, diagnostics: channel.diagnosticOutput))
    }
}
