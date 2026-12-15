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
    }

    // Login shells also run for fallback and reconnect tests. Give the
    // XCTest host a private home even when invoked directly from Xcode.
    private static let testHome: URL? = {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return nil }
        return AppPaths.stageDirectory?.appendingPathComponent("Shell-" + UUID().uuidString, isDirectory: true)
    }()

    private static func shellEnvironment(for preset: Preset?) throws(PTYError) -> [String: String] {
        var environment: [String: String]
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
        }
        // A preset adds and overrides, never removes (`SECURITY.md` §4.3).
        for (key, value) in preset?.environment ?? [:] { environment[key] = value }
        return environment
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
        directoryCheckTimeout: DispatchTimeInterval = .milliseconds(500)
    ) throws(PTYError) -> Started {
        // An uninstalled preset shell degrades to a working terminal.
        let environment = try shellEnvironment(for: preset)
        let configured = preset?.shell ?? configuredShell ?? (testHome == nil
            ? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh" : "/bin/sh")
        let arguments = preset.map { $0.arguments.isEmpty ? ["-l"] : $0.arguments } ?? ["-l"]
        let home = testHome?.path ?? NSHomeDirectory()
        // From Finder the app's cwd is "/"; start where a login shell would.
        let preferred = preset?.directory ?? directory ?? home
        // `posix_spawn` changes into the directory on this thread — the main
        // one — and a mount that stopped answering blocks it there. Checked
        // first, bounded; unconfirmed, it is skipped like a missing one. What
        // remains is the moment between that check and the spawn, for a mount
        // that fails in it: only moving the spawn off this thread would close it.
        let preferredUsable =
            preferred == home || (directoryChecked && preset?.directory == nil)
            || !PathProbe.directories(among: [preferred], timeout: directoryCheckTimeout).isEmpty
        struct Attempt {
            var shell: String
            var directory: String
            var notice: String?
        }
        let zshNotice = L10n.format("failure.notice.fallbackShell", "/bin/zsh")
        let attempts = [
            Attempt(shell: configured, directory: preferred),
            Attempt(shell: configured, directory: home, notice: L10n.text("failure.notice.fallbackDirectory")),
            Attempt(shell: "/bin/zsh", directory: preferred, notice: zshNotice),
            Attempt(shell: "/bin/zsh", directory: home, notice: zshNotice),
            Attempt(shell: "/bin/sh", directory: "/", notice: L10n.format("failure.notice.fallbackShell", "/bin/sh")),
        ].filter { preferredUsable || $0.directory != preferred }
        var attempted = Set<String>()
        var lastError = PTYError.spawnFailed(code: ENOENT)
        for attempt in attempts {
            // Identical rungs only delay the failure view.
            guard attempted.insert("\(attempt.shell)\u{0}\(attempt.directory)").inserted
            else { continue }
            // Only for the preset's own shell; a fallback may not understand them.
            let attemptArguments = attempt.shell == configured ? arguments : ["-l"]
            let prepared = directoryCompletion || historySuggestions
                ? ZshBootstrap.prepare(environment, executable: attempt.shell, arguments: attemptArguments,
                    directoryCompletion: directoryCompletion, historySuggestions: historySuggestions)
                : ZshBootstrap.Prepared(environment: environment)
            do {
                let session = try TerminalSession(
                    executable: attempt.shell, arguments: attemptArguments,
                    environment: prepared.environment, size: size,
                    workingDirectory: attempt.directory,
                    // Applies to new sessions: shrinking a live one would drop lines.
                    scrollbackLimit: scrollbackLimit, commandHistoryLimit: commandHistoryLimit,
                    imageBudget: .app, directoryCompletionToken: prepared.token)
                return Started(
                    session: session, notice: attempt.notice,
                    executable: attempt.shell, arguments: attemptArguments, bootstrapFolder: prepared.folder)
            } catch {
                if let folder = prepared.folder { ZshBootstrap.remove(folder) }
                lastError = error
            }
        }
        throw lastError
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
        configuration: Configuration, preset: Preset?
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
                            historySuggestions: configuration.historySuggestions)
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
        workingDirectory: String?
    ) throws(PTYError) -> Started {
        var environment = try shellEnvironment(for: preset)
        var folder: URL?
        var token: String?
        if configuration.directoryCompletion || configuration.historySuggestions {
            let prepared = ZshBootstrap.prepare(
                environment, executable: command.executable, arguments: command.arguments,
                directoryCompletion: configuration.directoryCompletion,
                historySuggestions: configuration.historySuggestions)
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
