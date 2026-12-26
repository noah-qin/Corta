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
import CortaSFTP
import CortaTerminal

/// What a pane's remote side needs from the pane: the session and what
/// spawned it, and a way to start over.
protocol PaneRemoteHost: PanePrivacy {
    var session: TerminalSession! { get }
    /// What actually spawned — after a fallback, not what was asked for.
    var launchedCommand: (executable: String, arguments: [String])? { get }
    /// The preset the pane was opened with, if any.
    var preset: Preset? { get }
    /// False for a pane whose setup failed.
    var isOperable: Bool { get }
    /// For toasts.
    var terminalView: TerminalView! { get }
    /// Tears the pane's session down and spawns again; `strictRespawn`
    /// reuses the recorded command exactly.
    func rebuildPane(strictRespawn: Bool)
}

/// One pane's remote side: whether the pane is talking to another
/// machine and which, the honest Reconnect that follows a dead connection —
/// or, confirmed, ends a hung one —
/// `path:line` references resolved on the remote host, and the way into
/// the SFTP browser.
///
/// The host a pane names is the remote shell's OSC 7 report — child
/// output — so nothing here connects anywhere on its own: the browser
/// asks before a first connection to a reported host (`RemoteHostConsent`),
/// and a remote reference opens only a managed local copy.
final class PaneRemote: NSObject, NSMenuItemValidation {
    weak var host: PaneRemoteHost?

    /// Shared by both readers of the state — the title's cached copy and
    /// one-off questions — so they supersede the same report.
    private var reportTracker = PaneRemoteState.ReportTracker()

    init(host: PaneRemoteHost? = nil) {
        self.host = host
    }

    /// A new session: no report has been seen from it.
    func reset() {
        reportTracker = PaneRemoteState.ReportTracker()
    }

    // MARK: - State

    /// Resolved now, paying the `tcgetpgrp`/`proc_name` syscalls, for one-off
    /// questions. The title reads its cached copy (`PaneWindowTitle`),
    /// keeping syscalls off the output path.
    var state: PaneRemoteState {
        guard let host, host.isOperable else { return .local }
        return resolveState()
    }

    /// One fresh read of the pane's remote state — the syscalls, the
    /// spawn record and the stale-report mask together. Both readers come
    /// through here so a report one of them saw the pane local behind is
    /// superseded for the other too.
    func resolveState() -> PaneRemoteState {
        guard let session = host?.session else { return .local }
        return reportTracker.resolve(
            remoteContext: session.remoteContext,
            hasForegroundJob: session.hasForegroundJob,
            foregroundProcessName: session.foregroundProcessName,
            childIsRemoteLauncher: childIsLiveLauncher,
            connectTarget: host?.preset?.connectTarget?.key)
    }

    /// The pane's own child is a live remote launcher, which the foreground
    /// signal can't see. Liveness is `exitStatus`: an exited `ssh` still
    /// showing output is dead, and its report stale.
    var childIsLiveLauncher: Bool {
        guard let host, let launchedCommand = host.launchedCommand,
            PaneRemoteState.isRemoteLauncher(executable: launchedCommand.executable)
        else { return false }
        return host.session != nil && host.session.pty.exitStatus == nil
    }

    // MARK: - Reconnect

    /// What actually spawned, or the preset's command if the spawn failed.
    var reconnectCommand: (executable: String, arguments: [String])? {
        if let launchedCommand = host?.launchedCommand { return launchedCommand }
        guard let shell = host?.preset?.shell else { return nil }
        return (shell, host?.preset?.arguments ?? [])
    }

    /// Only for a remote launcher whose child is gone: a local shell has Try
    /// Again, and a live `ssh` has to be killed first (`canKillAndReconnect`).
    ///
    /// No Corta-side `ControlMaster`: an opaque master process whose lifetime
    /// Corta owns, coupling panes by host. The system `/usr/bin/ssh` already
    /// honours the user's own `Control*` settings, with ssh owning the
    /// lifetime.
    var canReconnect: Bool {
        guard let command = reconnectCommand,
            PaneRemoteState.isRemoteLauncher(executable: command.executable)
        else { return false }
        guard let session = host?.session else { return true }
        return session.pty.exitStatus != nil
    }

    /// Whether the command reattaches a multiplexer (`tmux attach`,
    /// `screen -r`). Copy only: Corta never claims to restore state.
    nonisolated static func reattachesSession(_ arguments: [String]) -> Bool {
        // Words, since `ssh host "tmux attach"` is the same command.
        let words = arguments.flatMap { $0.split(separator: " ").map(String.init) }
        for (index, word) in words.enumerated() {
            let rest = words[(index + 1)...]
            switch word {
            case "tmux":
                if let verb = rest.first(where: { !$0.hasPrefix("-") }),
                    ["attach", "attach-session", "a"].contains(verb)
                { return true }
            case "screen":
                // `-r`, `-x` and combinations reattach.
                if rest.contains(where: { $0.hasPrefix("-r") || $0.hasPrefix("-x") }) {
                    return true
                }
            default:
                continue
            }
        }
        return false
    }

    // MARK: - The connection

    /// Where this pane's connection goes, as Corta names it: the target it
    /// was opened with, or the destination in the ssh argv it spawned. The
    /// argv is the user's own command, never child output; it still passes
    /// the check a typed host does before it is shown.
    var connectionHost: String? {
        if let target = host?.preset?.connectTarget { return target.displayName }
        guard let command = host?.launchedCommand,
            (command.executable as NSString).lastPathComponent == "ssh",
            let destination = Self.sshDestination(command.arguments)
        else { return nil }
        return SSHTarget.named(destination)?.displayName
    }

    /// ssh's destination: the first word that is neither an option nor an
    /// option's value (`ssh(1)`'s synopsis), `ssh://` and a port stripped, and
    /// `-l`'s user put in front when it names none of its own.
    nonisolated static func sshDestination(_ arguments: [String]) -> String? {
        // The options that take a value, as one letter each.
        let valued = Set("BbcDEeFIiJLlmOoPpQRSWw")
        var user: String?
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let word = arguments[index]
            if word == "--" {
                index += 1
                break
            }
            guard word.hasPrefix("-"), word.count > 1 else { break }
            // A cluster of flags, the last of which may take the next word.
            let letters = word.dropFirst()
            if let at = letters.firstIndex(where: { valued.contains($0) }) {
                // `-p22`: the value is attached; `-p 22`: it is the next word.
                let attached = String(letters[letters.index(after: at)...])
                if attached.isEmpty { index += 1 }
                if letters[at] == "l" {
                    user = attached.isEmpty ? (index < arguments.endIndex ? arguments[index] : nil) : attached
                }
            }
            index += 1
        }
        guard index < arguments.endIndex else { return nil }
        var destination = Self.withoutSSHURL(arguments[index])
        guard !destination.isEmpty else { return nil }
        if let user, !destination.contains("@") { destination = "\(user)@\(destination)" }
        return destination
    }

    /// `ssh://[user@]host[:port][/…]` as `[user@]host`; any other word as
    /// it is.
    private nonisolated static func withoutSSHURL(_ word: String) -> String {
        guard word.hasPrefix("ssh://") else { return word }
        var destination = String(word.dropFirst("ssh://".count))
        if let slash = destination.firstIndex(of: "/") { destination = String(destination[..<slash]) }
        if let colon = destination.lastIndex(of: ":"), !destination.hasSuffix("]") {
            destination = String(destination[..<colon])
        }
        return destination
    }

    private var establishedWatch: Timer?

    /// A connection opened from the connect dialog is a recent host once it
    /// is established — when ssh has a terminal on the server and has put
    /// this one in raw mode — not when Connect was pressed: a refused host,
    /// or one with no shell (a git host), never becomes one. Checked once a
    /// second until then or until the child exits; nothing on the output
    /// path.
    func watchForEstablishedConnection() {
        establishedWatch?.invalidate()
        establishedWatch = nil
        guard host?.isPrivate != true, let target = host?.preset?.connectTarget,
            let session = host?.session else { return }
        establishedWatch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak session] timer in
            // A pane freed without a teardown leaves no one to stop it.
            guard self != nil else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self?.checkEstablished(session, target: target) }
        }
    }

    private func checkEstablished(_ session: TerminalSession?, target: SSHTarget) {
        guard let session, host?.session === session, session.pty.exitStatus == nil else {
            stopWatchingConnection()
            return
        }
        guard session.pty.isInRawMode else { return }
        stopWatchingConnection()
        recentHosts.record(target)
    }

    /// Where an established connection is recorded; a test's own file.
    var recentHosts = RecentHostsStore.shared

    func stopWatchingConnection() {
        establishedWatch?.invalidate()
        establishedWatch = nil
    }

    @objc func reconnectRemote(_: Any?) {
        guard canReconnect else { return }
        host?.rebuildPane(strictRespawn: true)
    }

    /// Asks whether to end the connection; a test answers for it. The pane's
    /// window has the sheet, Cancel its default.
    var confirmKill: @MainActor (_ host: String?, _ window: NSWindow?, _ answer: @escaping (Bool) -> Void) -> Void =
        { PaneRemote.askToKill(host: $0, window: $1, answer: $2) }

    /// Never "restored": the process and remote state are gone. A reattach
    /// command gets the credit, attaching to whatever exists now.
    var reconnectNotice: String {
        if let command = reconnectCommand, Self.reattachesSession(command.arguments) {
            return L10n.text("toast.reconnectedReattach")
        }
        return L10n.text("toast.reconnected")
    }

    // MARK: - Remote references

    /// The remote counterpart of `PanePointer.ResolvedFileReference`.
    nonisolated struct ResolvedReference: Equatable {
        var host: String
        var remotePath: String
        var line: Int
        var column: Int?
        var range: SelectionRange
    }

    /// Resolves against the remote host and directory, or refuses; pure.
    /// Refused: `.remoteUnknown`, `.unknown`, and `~` paths (the remote home
    /// isn't knowable).
    nonisolated static func resolve(
        _ reference: FileReferenceDetection.Reference, state: PaneRemoteState
    ) -> ResolvedReference? {
        let host: String
        let directory: String
        switch state {
        case .remote(let reported, let reportedDirectory, _):
            // The host is a remote shell's report; it reaches ssh only if it
            // could have been typed (`RemoteHostName`), and as Corta names it.
            guard let target = SSHTarget.named(reported) else { return nil }
            host = target.key
            directory = reportedDirectory
        case .connected(let key, let reportedDirectory?):
            host = key
            directory = reportedDirectory
        default:
            return nil
        }
        let path = reference.path
        guard !path.hasPrefix("~") else { return nil }
        let absolute =
            path.hasPrefix("/") ? path : RemotePath.join(directory, path)
        return ResolvedReference(
            host: host, remotePath: RemotePath.normalized(absolute),
            line: reference.line, column: reference.column, range: reference.range)
    }

    /// A detected reference resolved against this pane's state now.
    func resolve(_ reference: FileReferenceDetection.Reference?) -> ResolvedReference? {
        guard host?.isPrivate != true, let reference else { return nil }
        return Self.resolve(reference, state: state)
    }

    /// Downloads or reuses the managed copy (`RemoteEditStore`,
    /// `RemoteEditCoordinator`) and opens it at the line, asynchronously;
    /// failures are toasts in the typed error's wording. Uploads are the
    /// coordinator's explicit step; nothing here writes anywhere but the
    /// managed copy.
    @discardableResult
    func open(_ reference: ResolvedReference) -> Bool {
        guard host?.isPrivate != true else { return false }
        let id = UUID()
        openTasks[id] = Task { [weak self] in
            defer { self?.openTasks[id] = nil }
            guard let self else { return }
            do {
                let result = try await RemoteEditCoordinator.shared.open(
                    host: reference.host, remotePath: reference.remotePath,
                    line: reference.line, column: reference.column)
                // `.editorUnavailable` has already said what to set, with the
                // settings button; only a launch that failed after a usable
                // command needs the toast.
                if result == .launchFailed {
                    host?.terminalView?.showToast(
                        L10n.text("toast.badOpenFileCommand"), kind: .warning)
                }
            } catch {
                let error = SFTPBrowserModel.sftpError(error)
                // A declined first connection is an answer, not a failure.
                if case .cancelled = error { return }
                host?.terminalView?.showToast(
                    SFTPBrowserModel.errorMessage(error, host: reference.host), kind: .warning)
            }
        }
        return true
    }

    /// The opens still connecting or downloading. A pane that closes takes
    /// its ⌘-clicks with it: the editor does not open later for a pane the
    /// user has already dismissed, and a connection nobody else waits for
    /// is given up (`RemoteEditCoordinator`).
    private var openTasks: [UUID: Task<Void, Never>] = [:]

    func cancelPendingOpens() {
        for (_, task) in openTasks { task.cancel() }
        openTasks = [:]
    }

    // MARK: - Browse Remote Files…

    /// `.remote` and `.connected` know the host; `.remoteUnknown` asks,
    /// since argv and screen text aren't honest sources. `.local` and
    /// `.unknown` get no offer. Pure, for tests.
    nonisolated static func canBrowseFiles(state: PaneRemoteState) -> Bool {
        switch state {
        case .remote, .connected, .remoteUnknown: return true
        case .local, .unknown: return false
        }
    }

    /// The host the Connect dialog offers this pane's files for, as Corta
    /// names it; nil for a pane that is remote by its foreground program
    /// alone, with no honest source naming the host.
    nonisolated static func browseHostName(state: PaneRemoteState) -> String? {
        switch state {
        case .remote(let reported, _, _): SSHTarget.named(reported)?.displayName
        case .connected(let key, _): SSHTarget.displayName(forKey: key)
        case .remoteUnknown, .local, .unknown: nil
        }
    }

    var canBrowseFiles: Bool {
        Self.canBrowseFiles(state: state)
    }

    @objc func browseRemoteFiles(_: Any?) {
        guard host?.isOperable == true else { return }
        let state = state
        guard Self.canBrowseFiles(state: state) else { return }
        SFTPBrowserController.show(for: state, isPrivate: host?.isPrivate == true)
    }

    // MARK: - Menu validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(reconnectRemote(_:)):
            // Only a dead remote launcher can reconnect.
            return canReconnect
        case #selector(killAndReconnectRemote(_:)):
            // Only a live one needs killing first.
            return canKillAndReconnect
        case #selector(browseRemoteFiles(_:)):
            // Remote panes only (an unknown host asks for one).
            return canBrowseFiles
        default:
            return true
        }
    }
}

// MARK: - Kill and Reconnect

extension PaneRemote {
    /// A remote launcher still running: a connection that has gone silent is
    /// indistinguishable from an idle one, so ending it is only ever asked for.
    var canKillAndReconnect: Bool {
        guard let command = reconnectCommand,
            PaneRemoteState.isRemoteLauncher(executable: command.executable),
            let session = host?.session
        else { return false }
        return session.pty.exitStatus == nil
    }

    /// Ends a live connection and runs its command again: `rebuildPane` hangs
    /// the session up, and its reader sends what ignores that `SIGKILL`.
    /// Everything the far end was running under it may stop, and the output
    /// is cleared, so it is never a keystroke away from happening unasked.
    @objc func killAndReconnectRemote(_: Any?) {
        guard canKillAndReconnect else { return }
        confirmKill(connectionHost, host?.terminalView?.window) { [weak self] confirmed in
            // The answer may have taken a while; a connection that died
            // meanwhile still wants the new one that was asked for.
            guard confirmed, let self, self.canKillAndReconnect || self.canReconnect else { return }
            self.host?.rebuildPane(strictRespawn: true)
        }
    }

    fileprivate static func askToKill(host: String?, window: NSWindow?, answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = host.map { L10n.format("remote.kill.title.host", $0) } ?? L10n.text("remote.kill.title")
        alert.informativeText = L10n.text("remote.kill.message")
        // Cancel first: Return must not end a connection that may only be idle.
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.addButton(withTitle: L10n.text("remote.kill.confirm"))
        guard let window else {
            answer(alert.runModal() == .alertSecondButtonReturn)
            return
        }
        alert.beginSheetModal(for: window) { answer($0 == .alertSecondButtonReturn) }
    }
}

/// Remote POSIX path arithmetic on strings only; `standardizingPath`
/// applies local rules.
enum RemotePath {
    nonisolated static func join(_ directory: String, _ name: String) -> String {
        directory == "/" ? "/\(name)" : "\(directory)/\(name)"
    }

    /// Resolves `.`, `..` and repeated separators, so one remote file is one
    /// managed copy.
    nonisolated static func normalized(_ path: String) -> String {
        var segments: [String] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".":
                continue
            case "..":
                // `..` at the root stays put, as in POSIX.
                if !segments.isEmpty { segments.removeLast() }
            default:
                segments.append(String(segment))
            }
        }
        return "/" + segments.joined(separator: "/")
    }
}
