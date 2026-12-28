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
import CortaTerminal
import Foundation
import Synchronization

/// Spawning a pane's child: the fallback ladder for an ordinary start, and
/// the exact command for a Reconnect.
nonisolated enum PaneSpawn {
    struct Started: Sendable {
        let session: TerminalSession
        /// A fallback was used, and the pane says so.
        let notice: String?
        /// The rung that succeeded, for `PaneRemoteState` and Reconnect.
        let executable: String
        let arguments: [String]
        /// The zsh wrapper folder the session started from, removed with it.
        var bootstrapFolder: URL?
        var directory: String?

        func discard() {
            session.stop()
            if let bootstrapFolder { ZshBootstrap.remove(bootstrapFolder) }
        }
    }

    // Login shells also run for fallback and reconnect tests. Give the
    // XCTest host a private home even when invoked directly from Xcode.
    private static let testHome: URL? = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return nil }
        return AppPaths.stageDirectory?.appendingPathComponent("Shell-" + UUID().uuidString, isDirectory: true)
    }()

    private static func shellEnvironment(
        for preset: Preset?, origin: Origin = .detached
    ) throws(PTYError) -> (environment: [String: String], cliBinDirectory: String?) {
        var environment: [String: String]
        var cliBinDirectory: String?
        if let testHome {
            do {
                try FileManager.default.createDirectory(
                    at: testHome, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw .spawnFailed(code: EACCES)
            }
            environment = ChildEnvironment.sanitized(inheriting: [
                "HOME": testHome.path, "ZDOTDIR": testHome.path, "TMPDIR": NSTemporaryDirectory(),
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh",
            ])
        } else {
            environment = ChildEnvironment.default()
            // Inject opt-in IPC variables after `ChildEnvironment.sanitized`,
            // which strips inherited `CORTA_*` variables.
            let ipc = CortaSocketServer.shared.childEnvironment(paneID: origin.paneID ?? "")
            for (key, value) in ipc.variables {
                environment[key] = value
            }
            if let binDir = ipc.cliBinDirectory {
                cliBinDirectory = binDir
                let currentPath = environment["PATH"] ?? ""
                let segments = currentPath.split(separator: ":").map(String.init)
                if !segments.contains(binDir) {
                    environment["PATH"] = currentPath.isEmpty ? binDir : "\(currentPath):\(binDir)"
                }
            }
        }
        // A preset adds and overrides, never removes (`SECURITY.md` §4.3).
        for (key, value) in preset?.environment ?? [:] { environment[key] = value }
        if origin == .privateSession { protectPrivateEnvironment(&environment) }
        return (environment, cliBinDirectory)
    }

    struct Attempt {
        var shell: String
        var directory: String
        var notice: String?
    }

    /// A skipped probe is unverified, not evidence of a missing directory.
    /// Verify search as well as read permission off the startup worker.
    static func directoryError(_ path: String) -> Int32 {
        var info = stat()
        guard stat(path, &info) == 0 else { return errno }
        guard info.st_mode & S_IFMT == S_IFDIR else { return ENOTDIR }
        return access(path, R_OK | X_OK) == 0 ? 0 : errno
    }

    private static func attempts(
        configured: String, preferred: String, home: String,
        strictDirectory: Bool, checked: Bool, timeout: DispatchTimeInterval = .milliseconds(500),
        probe: @escaping @Sendable (String) -> Int32 = directoryError
    ) throws(PTYError) -> [Attempt] {
        let zshNotice = L10n.format("failure.notice.fallbackShell", "/bin/zsh")
        let shellNotice = L10n.format("failure.notice.fallbackShell", "/bin/sh")
        if strictDirectory {
            guard WorkspacePaneStart.validPath(preferred) else { throw .spawnFailed(code: EINVAL) }
            if !checked {
                var budgetExhausted = false
                let probed = PathProbe.answer(
                    timeout: timeout, onBudgetExhausted: { budgetExhausted = true }, { probe(preferred) })
                // A skipped probe is unverified, not a timeout and not a miss.
                let code = budgetExhausted ? EBUSY : (probed ?? ETIMEDOUT)
                guard code == 0 else { throw .spawnFailed(code: code) }
            }
            return [
                Attempt(shell: configured, directory: preferred),
                Attempt(shell: "/bin/zsh", directory: preferred, notice: zshNotice),
                Attempt(shell: "/bin/sh", directory: preferred, notice: shellNotice),
            ]
        }
        let usable = preferred == home || checked
            || !PathProbe.directories(among: [preferred], timeout: timeout).isEmpty
        return [
            Attempt(shell: configured, directory: preferred),
            Attempt(shell: configured, directory: home, notice: L10n.text("failure.notice.fallbackDirectory")),
            Attempt(shell: "/bin/zsh", directory: preferred, notice: zshNotice),
            Attempt(shell: "/bin/zsh", directory: home, notice: zshNotice),
            Attempt(shell: "/bin/sh", directory: "/", notice: shellNotice),
        ].filter { usable || $0.directory != preferred }
    }

    /// Degrades rather than fails: `$SHELL` and the directory can each be stale
    /// (uninstalled shell, unmounted volume), and neither alone may abort the
    /// pane. Each is dropped in turn; `/bin/sh` in `/` is guaranteed by POSIX.
    /// - Parameter size: the grid the child starts at.
    /// - Parameter directory: where it starts; dropped when it is unusable.
    /// - Parameter directoryChecked: the startup phase already verified the
    ///   directory off the main thread; do not probe it again while opening.
    /// - Parameter scrollbackLimit: the history cap, in lines.
    /// - Parameter commandHistoryLimit: the OSC 133 records kept.
    /// - Parameter preset: the shell, directory and environment it names.
    /// - Parameter configuredShell: a parameter so tests can stage a missing
    ///   shell without setting `$SHELL` for anything else.
    /// - Parameter directoryCompletion: whether zsh gets the bundled hint
    ///   integration.
    /// - Parameter historySuggestions: whether zsh suggests history suffixes.
    /// - Parameter directoryCheckTimeout: how long the off-main existence
    ///   check of `directory` may take before the next rung.
    static func start(
        size: TerminalSize, directory: String?, directoryChecked: Bool = false, scrollbackLimit: Int,
        commandHistoryLimit: Int = CommandRecordStore.defaultCapacity, preset: Preset? = nil,
        configuredShell: String? = nil, directoryCompletion: Bool = true, historySuggestions: Bool = true,
        directoryCheckTimeout: DispatchTimeInterval = .milliseconds(500), strictDirectory: Bool = false,
        // Test seams: production callers leave the defaults in place.
        probe: @escaping @Sendable (String) -> Int32 = directoryError,
        beforeSpawn: ((Attempt) throws(PTYError) -> Void)? = nil, exactPreset: Bool = false,
        requireResolvedDirectory: Bool = false,
        origin: Origin = .detached
    ) throws(PTYError) -> Started {
        guard !requireResolvedDirectory || strictDirectory else { throw .spawnFailed(code: EINVAL) }
        guard !strictDirectory || (directory != nil && preset == nil) else { throw .spawnFailed(code: EINVAL) }
        // An uninstalled preset shell degrades to a working terminal.
        let (environment, cliBinDirectory) = try shellEnvironment(for: preset, origin: origin)
        let configured = preset?.shell ?? configuredShell ?? (testHome == nil
            ? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" : "/bin/sh")
        let arguments = preset.map { $0.arguments.isEmpty ? ["-l"] : $0.arguments } ?? ["-l"]
        let home = testHome?.path ?? NSHomeDirectory()
        // From Finder the app's cwd is "/"; start where a login shell would.
        let preferred = preset?.directory ?? directory ?? home
        let attempts = try attempts(
            configured: configured, preferred: preferred, home: home, strictDirectory: strictDirectory || exactPreset,
            checked: directoryChecked && preset?.directory == nil, timeout: directoryCheckTimeout, probe: probe)
        var attempted = Set<String>()
        var lastError = PTYError.spawnFailed(code: ENOENT)
        for attempt in attempts.prefix(exactPreset ? 1 : attempts.count) {
            // Identical rungs only delay the failure view.
            guard attempted.insert("\(attempt.shell)\u{0}\(attempt.directory)").inserted
            else { continue }
            // Only for the preset's own shell; a fallback may not understand them.
            let attemptArguments = attempt.shell == configured ? arguments : ["-l"]
            let needsHooks = directoryCompletion || historySuggestions || cliBinDirectory != nil
            let prepared = needsHooks || origin == .privateSession
                ? ZshBootstrap.prepare(environment, executable: attempt.shell, arguments: attemptArguments,
                    directoryCompletion: directoryCompletion, historySuggestions: historySuggestions,
                    extraPathDirectory: cliBinDirectory, privateSession: origin == .privateSession)
                : ZshBootstrap.Prepared(environment: environment)
            do throws(PTYError) {
                var resolved: ResolvedDirectory?
                if requireResolvedDirectory {
                    resolved = try resolve(attempt.directory, timeout: directoryCheckTimeout)
                }
                try beforeSpawn?(attempt)
                let session = try TerminalSession(
                    executable: attempt.shell, arguments: attemptArguments,
                    environment: prepared.environment, size: size,
                    workingDirectory: attempt.directory, resolvedDirectory: resolved,
                    // Applies to new sessions: shrinking a live one would drop lines.
                    scrollbackLimit: scrollbackLimit, commandHistoryLimit: commandHistoryLimit,
                    imageBudget: .app, directoryCompletionToken: prepared.token)
                return Started(
                    session: session, notice: attempt.notice,
                    executable: attempt.shell, arguments: attemptArguments, bootstrapFolder: prepared.folder,
                    directory: attempt.directory)
            } catch {
                if let folder = prepared.folder { ZshBootstrap.remove(folder) }
                if strictDirectory, probe(attempt.directory) != 0 { throw error }
                lastError = error
            }
        }
        throw lastError
    }

    private static func resolve(_ path: String, timeout: DispatchTimeInterval) throws(PTYError) -> ResolvedDirectory {
        let result = PathProbe.answer(timeout: timeout) {
            Result<ResolvedDirectory, PTYError> { () throws(PTYError) in
                try ResolvedDirectory(path: path)
            }
        }
        guard let result else { throw PTYError.spawnFailed(code: ETIMEDOUT) }
        return try result.get()
    }

    private static let restoreQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Corta restored shell startup"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    /// Layout and rendering stay on the main actor. Only directory checks,
    /// wrapper writes and PTY creation run on bounded workers.
    static func startRestored(
        size: TerminalSize, directory: String?, directoryChecked: Bool,
        configuration: Configuration, preset: Preset?, strictDirectory: Bool = false, exactPreset: Bool = false,
        requireResolvedDirectory: Bool = false, origin: Origin = .detached
    ) async -> Result<Started, PTYError>? {
        let cancelled = Atomic(false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                restoreQueue.addOperation {
                    guard !cancelled.load(ordering: .relaxed) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let result = Result {
                        () throws(PTYError) -> Started in
                        try start(size: size, directory: directory, directoryChecked: directoryChecked,
                            scrollbackLimit: configuration.scrollbackLines,
                            commandHistoryLimit: configuration.commandHistoryLimit, preset: preset,
                            directoryCompletion: configuration.directoryCompletion,
                            historySuggestions: configuration.historySuggestions, strictDirectory: strictDirectory,
                            beforeSpawn: { (_) throws(PTYError) in
                                if cancelled.load(ordering: .relaxed) { throw .spawnFailed(code: ECANCELED) }
                            }, exactPreset: exactPreset, requireResolvedDirectory: requireResolvedDirectory,
                            origin: origin)
                    }
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancelled.store(true, ordering: .relaxed)
        }
    }

    /// The recorded command, exactly — a fallback would silently turn a remote
    /// pane into a local shell.
    static func respawn(
        _ command: (executable: String, arguments: [String]),
        size: TerminalSize, configuration: Configuration, preset: Preset?,
        workingDirectory: String?, origin: Origin = .detached
    ) throws(PTYError) -> Started {
        let (baseEnvironment, cliBinDirectory) = try shellEnvironment(for: preset, origin: origin)
        var environment = baseEnvironment
        var folder: URL?
        var token: String?
        let needsHooks = configuration.directoryCompletion || configuration.historySuggestions || cliBinDirectory != nil
        if needsHooks || origin == .privateSession {
            let prepared = ZshBootstrap.prepare(
                environment, executable: command.executable, arguments: command.arguments,
                directoryCompletion: configuration.directoryCompletion,
                historySuggestions: configuration.historySuggestions,
                extraPathDirectory: cliBinDirectory, privateSession: origin == .privateSession)
            environment = prepared.environment
            folder = prepared.folder
            token = prepared.token
        }
        do {
            // A local cwd for the launcher; the remote side lands where it lands.
            let session = try TerminalSession(
                executable: command.executable, arguments: command.arguments,
                environment: environment, size: size,
                workingDirectory: usableDirectory(preset?.directory ?? workingDirectory),
                scrollbackLimit: configuration.scrollbackLines,
                commandHistoryLimit: configuration.commandHistoryLimit,
                imageBudget: .app, directoryCompletionToken: token)
            return Started(
                session: session, notice: nil, executable: command.executable,
                arguments: command.arguments, bootstrapFolder: folder)
        } catch {
            if let folder { ZshBootstrap.remove(folder) }
            throw error
        }
    }

    /// `directory` if it answers as one within the check's bound, else home:
    /// spawning into a mount that stopped answering blocks the main thread.
    private static func usableDirectory(_ directory: String?) -> String {
        let home = testHome?.path ?? NSHomeDirectory()
        guard let directory, directory != home else { return home }
        let found = PathProbe.directories(among: [directory], timeout: .milliseconds(500))
        return found.isEmpty ? home : directory
    }

    /// Casts to `PTYError`, not `CustomStringConvertible`: every `Error` now
    /// conforms to that, so the `localizedDescription` fallback would never run.
    static func describe(_ error: Error) -> String {
        (error as? PTYError)?.description ?? error.localizedDescription
    }
}

extension ImageMemoryBudget {
    /// Every pane's Kitty images together (`SECURITY.md` §3): one hostile
    /// stream per pane could otherwise retain a pane budget in each.
    nonisolated static let app = ImageMemoryBudget()
}

extension PaneSpawn {
    /// A private spawn cannot carry a regular pane's authority. Tests and
    /// probes that launch without a window have no IPC identity either.
    nonisolated enum Origin: Sendable, Equatable {
        case regular(UUID)
        case privateSession
        case detached

        var paneID: String? {
            guard case .regular(let id) = self else { return nil }
            return id.uuidString
        }
    }

    /// Apply after preset overrides, also when the zsh wrapper is unavailable.
    /// A shell's own scripts and a remote host can still log independently.
    nonisolated static func protectPrivateEnvironment(_ environment: inout [String: String]) {
        environment[CortaIPCProtocol.socketVariable] = nil
        environment[CortaIPCProtocol.tokenVariable] = nil
        environment[CortaIPCProtocol.paneIDVariable] = nil
        environment["HISTFILE"] = "/dev/null"
        environment["SHELL_SESSIONS_DISABLE"] = "1"
    }
}
