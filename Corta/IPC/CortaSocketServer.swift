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

import CortaIPC
import Darwin
import Foundation
import Security
import Synchronization

/// Opt-in local Unix domain socket IPC server for Corta's bundled `corta` CLI.
///
/// Mirrors `SSHAskpassBroker`'s security posture:
/// - Socket lives inside a fresh `0700` directory in `NSTemporaryDirectory()` (`mkdtemp`),
///   with socket permissions `0600`.
/// - Every connection is verified with `getpeereid` (same effective UID as Corta).
/// - Every request must carry the per-pane 32-byte random hex token (`CORTA_IPC_TOKEN`),
///   compared in constant time.
/// - Bounded concurrent readers (`readingClientLimit`), byte cap (`requestLimit`),
///   and `SuspendingClock` read/write timeouts.
/// - Supports hot `start()` / `stop()` cycles when `simulator-cli` is toggled in Settings;
///   stopping removes the socket directory and cleans up temporary screenshots immediately.
nonisolated final class CortaSocketServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (CortaIPCRequest) async -> CortaIPCResponse

    static let shared = CortaSocketServer()
    static let readingClientLimit = 16

    private struct State {
        var source: DispatchSourceRead?
        var directory: String?
        var socketPath: String?
        var tokens: [String: String] = [:]
        var jobs: [UUID: (pane: String, task: Task<Void, Never>)] = [:]
    }

    private let baseDirectory: String
    private let requestHandler: RequestHandler
    private let requestTimeoutSeconds: Double
    private let acceptQueue = DispatchQueue(label: "dev.noahqin.Corta.ipc")
    private let state = Mutex(State())
    private let readingClients: PathProbe.Budget

    init(
        baseDirectory: String = NSTemporaryDirectory(),
        requestTimeoutSeconds: Double = 5,
        readingClientLimit: Int = CortaSocketServer.readingClientLimit,
        requestHandler: @escaping RequestHandler = { await CortaIPCRouter.handle($0) }
    ) {
        self.baseDirectory = baseDirectory
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.readingClients = PathProbe.Budget(limit: readingClientLimit)
        self.requestHandler = requestHandler
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        state.withLock { $0.socketPath != nil && $0.source != nil }
    }

    var activeSocketPath: String? {
        state.withLock { $0.socketPath }
    }

    func hasToken(paneID: String) -> Bool {
        state.withLock { $0.tokens[paneID] != nil }
    }

    func revoke(paneID: String, keepingToken: Bool = false) {
        let tasks = state.withLock { state in
            if !keepingToken { state.tokens.removeValue(forKey: paneID) }
            return state.jobs.values.filter { $0.pane == paneID }.map(\.task)
        }
        for task in tasks { task.cancel() }
        // A temporary restriction can remove input or install alone. Capture
        // revocation is handled synchronously by SimulatorAuthorization.
        if self === Self.shared, !keepingToken {
            Task { @MainActor in SimulatorRecordings.shared.retirePane(paneID) }
        }
    }

    /// Starts listening if not already running. Returns `true` when active.
    @discardableResult
    func start() -> Bool {
        state.withLock { state -> Bool in
            if state.socketPath != nil, state.source != nil { return true }
            let template = (baseDirectory as NSString)
                .appendingPathComponent("\(CortaIPCProtocol.socketDirectoryPrefix)\(getpid()).XXXXXX")
            var buffer = Array(template.utf8CString)
            guard let made = mkdtemp(&buffer) else { return false }
            let directory = String(cString: made)
            chmod(directory, 0o700)
            let path = (directory as NSString).appendingPathComponent(CortaIPCProtocol.socketFileName)
            let listener = socket(AF_UNIX, SOCK_STREAM, 0)
            guard listener >= 0, var address = CortaIPCSocket.socketAddress(path) else {
                if listener >= 0 { close(listener) }
                rmdir(directory)
                return false
            }
            _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(listener, 8) == 0
            else {
                close(listener)
                unlink(path)
                rmdir(directory)
                return false
            }

            let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: acceptQueue)
            source.setEventHandler { [weak self] in self?.acceptOne(on: listener) }
            source.setCancelHandler { close(listener) }
            source.resume()

            state.source = source
            state.directory = directory
            state.socketPath = path
            return true
        }
    }

    /// Stops listening, deletes the socket and its directory, and cleans up
    /// this run's temporary screenshot directory. Safe to call repeatedly and
    /// allows `start()` again later.
    func stop() {
        let (source, directory, path, jobs) = state.withLock { state in
            defer {
                state.source = nil
                state.directory = nil
                state.socketPath = nil
                state.tokens.removeAll()
                state.jobs.removeAll()
            }
            return (state.source, state.directory, state.socketPath, state.jobs)
        }
        for job in jobs.values { job.task.cancel() }
        if self === Self.shared {
            let stopped = ContinuousClock.now
            Task { @MainActor in SimulatorRecordings.shared.withdrawCapture(at: stopped) }
        }
        source?.cancel()
        if let path { unlink(path) }
        if let directory { rmdir(directory) }
        SimulatorTempStorage.shared.cleanUpCurrentRun()
    }

    /// Returns the environment variables and bundled `bin` folder to expose to
    /// a newly spawned terminal shell while the IPC server is running.
    func childEnvironment(paneID: String) -> (variables: [String: String], cliBinDirectory: String?) {
        let snapshot = state.withLock { state -> (String?, String?) in
            guard state.socketPath != nil, !paneID.isEmpty else { return (nil, nil) }
            if state.tokens[paneID] == nil { state.tokens[paneID] = Self.makeToken() }
            return (state.socketPath, state.tokens[paneID])
        }
        guard let socketPath = snapshot.0, let token = snapshot.1 else {
            return ([:], nil)
        }
        var variables: [String: String] = [
            CortaIPCProtocol.socketVariable: socketPath,
            CortaIPCProtocol.tokenVariable: token,
        ]
        if !paneID.isEmpty {
            variables[CortaIPCProtocol.paneIDVariable] = paneID
            variables["CORTA_SIMULATOR_CLI"] = "1"
        }
        let binDir = Self.bundledCLIBinDirectory()
        return (variables, binDir)
    }

    /// Returns `Corta.app/Contents/Resources/bin` when the bundled `corta`
    /// executable exists there.
    static func bundledCLIBinDirectory(bundle: Bundle = .main) -> String? {
        guard let resources = bundle.resourceURL else { return nil }
        let binDir = resources.appendingPathComponent("bin", isDirectory: true)
        let executable = binDir.appendingPathComponent("corta")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return nil
        }
        return binDir.path
    }

    /// Removes orphaned `c-ipc.<pid>.<6chars>` directories left behind by dead
    /// processes (for example after a crash or force quit).
    static func pruneAbandoned(in baseDirectory: String = NSTemporaryDirectory()) {
        let manager = FileManager.default
        let prefix = CortaIPCProtocol.socketDirectoryPrefix
        for name in (try? manager.contentsOfDirectory(atPath: baseDirectory)) ?? [] where name.hasPrefix(prefix) {
            let parts = name.dropFirst(prefix.count).split(separator: ".", maxSplits: 1)
            guard parts.count == 2, parts[1].count == 6,
                let pid = Int32(parts[0]), pid > 0, kill(pid, 0) == -1, errno == ESRCH
            else { continue }
            let path = (baseDirectory as NSString).appendingPathComponent(name)
            var info = stat()
            guard lstat(path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR
            else { continue }
            unlink((path as NSString).appendingPathComponent(CortaIPCProtocol.socketFileName))
            rmdir(path)
        }
    }

    private static func makeToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func acceptOne(on listener: Int32) {
        let descriptor = accept(listener, nil, nil)
        guard descriptor >= 0 else { return }
        guard readingClients.take() else {
            close(descriptor)
            return
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(descriptor, &euid, &egid) == 0, euid == getuid() else {
            close(descriptor)
            readingClients.give()
            return
        }

        let readingClients = readingClients
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                close(descriptor)
                readingClients.give()
                return
            }
            self.handleClient(descriptor: descriptor)
        }
    }
}

nonisolated extension CortaSocketServer {
    private func handleClient(descriptor: Int32) {
        let line = CortaIPCSocket.readLine(
            from: descriptor,
            limit: CortaIPCProtocol.requestLimit,
            timeoutSeconds: requestTimeoutSeconds)
        var handedOff = false
        defer { if !handedOff { readingClients.give() } }

        guard let line else {
            sendAndClose(
                CortaIPCResponse.failure(code: "INVALID_REQUEST", message: "Request timed out, empty, or too large."),
                to: descriptor)
            return
        }

        guard let request = decodeRequest(line, descriptor: descriptor) else { return }

        let id = UUID()
        let handler = requestHandler
        let budget = readingClients
        handedOff = state.withLock { state in
            guard let pane = request.paneId, let token = state.tokens[pane],
                CortaIPCSocket.constantTimeEqual(request.token, token) else { return false }
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                defer {
                    self?.state.withLock { $0.jobs[id] = nil }
                    budget.give()
                }
                let timeout = CortaIPCAction(rawValue: request.action)?.clientTimeoutSeconds ?? 10
                let response = await withTaskGroup(of: CortaIPCResponse.self) { group in
                    group.addTask { await handler(request) }
                    group.addTask {
                        try? await Task.sleep(for: .seconds(timeout - 2))
                        return .failure(code: "TIMEOUT", message: "Simulator operation ended before completion.")
                    }
                    let first = await group.next()
                    group.cancelAll()
                    return first ?? .failure(code: "CANCELLED", message: "IPC stopped.")
                }
                let reply = Task.isCancelled
                    ? CortaIPCResponse.failure(code: "CANCELLED", message: "IPC permission changed.") : response
                Self.sendAndClose(reply, to: descriptor)
            }
            state.jobs[id] = (pane, task)
            return true
        }
        if !handedOff {
            sendAndClose(.failure(code: "UNAUTHORIZED", message: "Invalid pane or token."), to: descriptor)
        }
    }

    private func decodeRequest(_ line: Data, descriptor: Int32) -> CortaIPCRequest? {
        let request: CortaIPCRequest
        do {
            request = try JSONDecoder().decode(CortaIPCRequest.self, from: line)
        } catch {
            sendAndClose(
                CortaIPCResponse.failure(code: "INVALID_JSON", message: "Malformed JSON request."),
                to: descriptor)
            return nil
        }

        guard request.version == CortaIPCProtocol.version else {
            sendAndClose(
                CortaIPCResponse.failure(
                    code: "UNSUPPORTED_VERSION",
                    message: "Unsupported protocol version \(request.version)."),
                to: descriptor)
            return nil
        }
        return request
    }

    private static func sendAndClose(_ response: CortaIPCResponse, to descriptor: Int32) {
        defer { close(descriptor) }
        guard let encoded = try? response.encodeLine() else { return }
        _ = CortaIPCSocket.writeAll(encoded, to: descriptor, timeoutSeconds: 5)
    }

    private func sendAndClose(_ response: CortaIPCResponse, to descriptor: Int32) {
        Self.sendAndClose(response, to: descriptor)
    }
}
