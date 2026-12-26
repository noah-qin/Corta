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
import CortaTerminal
import CortaPOSIX
import Darwin

/// Event-driven pane metadata. Output, prompt return, attention and exit are
/// facts; silence is deliberately not interpreted with a polling timer.
@MainActor
final class PaneAgents {
    weak var host: TerminalPaneViewController?
    private(set) var status: ProgramStatus?
    private(set) var progress: ProgramProgress?
    private var fallback: ProgramStatus?
    private var fallbackProcess: String?
    private var lastProcessRead: TimeInterval = 0
    private var sawSignals = false
    private var waitingEpisode: Int?
    /// The trusted waits seen at the last read, by `ProgramStatus.wait` and
    /// `waitEntry`: an unverified record can neither open nor hold an episode.
    private var trustedWaits: Set<Int> = []
    private var trustedEntries: Set<Int> = []
    private var trustedEpisode = 0
    private var sessionHasExited = false
    private var attentionRequest: Int?
    private var processRefresh: DispatchWorkItem?
    /// The reported status is a `blocked` report from a pane whose foreground
    /// program is not a known agent: shown as State unknown, labelled unverified.
    private(set) var statusIsUnverified = false
    /// Who began a wait, as the session stamped it with the bytes. Tests inject one.
    var reporter: @MainActor (ProgramStatus) -> ForegroundProgram? = { $0.reporter }
    /// The last verdict: a wait is reported again with every redraw, and its
    /// reporter changes only with a new wait.
    private var verdict: Verdict?
    private struct Verdict {
        var program: ForegroundProgram?
        var configured: String
        var isAgent: Bool
    }

    init(host: TerminalPaneViewController) { self.host = host }

    var visible: Bool {
        guard let host, let window = host.view.window else { return false }
        return NSApp.isActive && window.occlusionState.contains(.visible)
            && !host.view.isHiddenOrHasHiddenAncestor
    }

    func reset() {
        if let attentionRequest { NSApp.cancelUserAttentionRequest(attentionRequest) }
        attentionRequest = nil
        processRefresh?.cancel(); processRefresh = nil
        if let host { AgentDirectory.updateWaiting(host.taskNotifier.paneID, blocked: false) }
        waitingEpisode = nil; statusIsUnverified = false
        trustedWaits = []; trustedEntries = []
        status = nil; progress = nil; fallback = nil; fallbackProcess = nil
        lastProcessRead = 0; sawSignals = false; sessionHasExited = false
        AgentDirectory.refresh()
    }

    func readOutput() {
        guard !sessionHasExited, let host, !host.didTeardown, let session = host.session else { return }
        let configuration = ConfigurationStore.shared.configuration
        guard let signals = session.takeProgramSignalsIfReady() else { return }
        // Drain the child signals, but keep this pane out of the Dock,
        // the global waiting queue and the notification centre.
        host.pointer.refreshProgramPointer(shape: signals.pointerShape)
        guard !host.isPrivate else { return }
        let reported = signals.statuses
        sawSignals = sawSignals || !reported.isEmpty
        if let attention = signals.attention { requestAttention(attention) }
        // Any bytes the pane prints can carry a wait: `cat` of a file, a
        // remote host, the body of a `curl`. Only an agent's raises attention.
        // Each wait is judged by who began it, not by a later one's sender.
        var unverified: Set<String> = []
        for (id, status) in reported where status.state == .blocked
            && !beganWithAgent(status, configured: configuration.agentProcesses) { unverified.insert(id) }
        let trusted = reported.filter { $0.value.state == .blocked && !unverified.contains($0.key) }.values
        let isBlocked = !trusted.isEmpty
        let blocked = trustedEdge(trusted)
        host.taskNotifier.setProgramBlocked(isBlocked, episode: trustedEpisode)
        // A leave/re-entry can happen between two coalesced UI reads.
        if isBlocked, let waitingEpisode, waitingEpisode != trustedEpisode {
            AgentDirectory.updateWaiting(host.taskNotifier.paneID, blocked: false)
        }
        waitingEpisode = isBlocked ? trustedEpisode : nil
        let queueChanged = AgentDirectory.updateWaiting(host.taskNotifier.paneID, blocked: isBlocked)
        let oldStatus = status
        let oldProgress = progress
        let oldUnverified = statusIsUnverified
        if configuration.agentStatus {
            updateStatus(session: session, signals: signals, unverified: unverified)
        } else { status = nil; progress = nil; statusIsUnverified = false }
        if let blocked, !visible {
            host.taskNotifier.noteProgramAttention(kind: blocked, in: host.view.window)
        }
        deliverNotifications(signals, host: host)
        let paneID = host.taskNotifier.paneID
        let statusChanged = queueChanged || oldStatus != status || oldUnverified != statusIsUnverified
        let progressChanged = oldProgress != progress
        if statusChanged || progressChanged {
            // A progress tick is not a new row. Tabs and the Dock still
            // refresh; the palette must not revalidate every command for it.
            AgentDirectory.refresh(changedPane: paneID, progressOnly: progressChanged && !statusChanged)
        } else if isBlocked, configuration.agentStatus {
            // A prompt can redraw or clear while the reported state stays the same.
            NotificationCenter.default.post(name: AgentDirectory.waitingScreenDidChange, object: paneID)
        }
    }

    private func deliverNotifications(_ signals: ProgramSignalSnapshot, host: TerminalPaneViewController) {
        for id in signals.closedNotificationIDs {
            var close = DesktopNotification()
            close.id = id; close.close = true
            host.taskNotifier.noteProgramNotification(close, visible: visible, focused: false, in: host.view.window)
        }
        if let notice = signals.notification {
            host.taskNotifier.noteProgramNotification(notice, visible: visible,
                focused: NSApp.isActive && host.view.window?.isKeyWindow == true && host.holdsWindowFocus,
                in: host.view.window)
        }
    }

    /// A trusted wait not seen at the last read is an edge, and its kind the
    /// notice's: an unverified record cannot replace or erase it. Entries
    /// that share nothing with the last read's begin a new episode, as when
    /// the agent left waiting and came back between two reads.
    private func trustedEdge(_ trusted: some Collection<ProgramStatus>) -> ProgramStatus.Kind?? {
        let waits = Set(trusted.compactMap(\.wait))
        let entries = Set(trusted.compactMap(\.waitEntry))
        if !entries.isEmpty, entries.isDisjoint(with: trustedEntries) { trustedEpisode += 1 }
        let fresh = trusted.filter { $0.wait.map { !trustedWaits.contains($0) } ?? false }
        trustedWaits = waits; trustedEntries = entries
        guard let newest = fresh.max(by: { ($0.wait ?? 0) < ($1.wait ?? 0) }) else { return nil }
        return .some(newest.kind)
    }

    private func beganWithAgent(_ status: ProgramStatus, configured: String) -> Bool {
        let program = reporter(status)
        if let verdict, verdict.program == program, verdict.configured == configured { return verdict.isAgent }
        let isAgent = Self.isAgent(program, configured: configured)
        verdict = Verdict(program: program, configured: configured, isAgent: isAgent)
        return isAgent
    }

    static let builtInAgents = ["claude", "claude-code", "codex", "gemini", "aider", "opencode",
        "agy", "antigravity"]
    private static let agentIcons: Set<ProgramIcon> = [.claude, .codex, .gemini, .antigravity, .opencode, .aider]
    /// Whether a wait comes from an agent: a member of the foreground group
    /// when it arrived is a built-in or configured agent by its executable,
    /// or an interpreter running one from a known install directory or from
    /// a global `node_modules` (npm's Codex is `node /opt/homebrew/bin/codex`).
    /// A project's own `node_modules` does not count. A script merely named
    /// after an agent is not one, and neither is `ssh`: a remote pane cannot
    /// name the program that reported. Answering the `?` probe proves nothing,
    /// since the same bytes can send it.
    static func isAgent(_ program: ForegroundProgram?, configured: String, installs: InstallPaths = .standard) -> Bool {
        guard let program else { return false }
        let names = Set(configured.split(separator: ",").map { String($0).lowercased() })
        return program.members.contains { member in
            // The same fold as `ProgramIcon.identify`: the kernel keeps the
            // executable's own spelling, so `AGY` is the same program as `agy`.
            let executable = (member.name as NSString).lastPathComponent.lowercased()
            if builtInAgents.contains(executable) || names.contains(executable) { return true }
            guard let entryPoint = member.entryPoint else {
                return agentIcons.contains(ProgramIcon.identify(member.name))
            }
            // Installed: an absolute path in a known bin, or under a global node_modules.
            guard entryPoint.hasPrefix("/"), installs.isTrustedInstallPath(entryPoint) else { return false }
            let entry = entryPoint.lowercased()
            return names.contains((entry as NSString).lastPathComponent)
                || agentIcons.contains(ProgramIcon.identify(member.name, entryPoint: entryPoint))
        }
    }

    /// Bounces the Dock icon as the program asked, replacing any earlier
    /// request; only while Corta is in the background.
    private func requestAttention(_ attention: ProgramAttention) {
        if let attentionRequest { NSApp.cancelUserAttentionRequest(attentionRequest) }
        attentionRequest = nil
        guard !NSApp.isActive else { return }
        switch attention {
        case .once: attentionRequest = NSApp.requestUserAttention(.informationalRequest)
        case .continuous: attentionRequest = NSApp.requestUserAttention(.criticalRequest)
        case .cancel: break
        }
    }

    /// The most urgent reported status, else the process fallback until a
    /// program has reported once; tab metadata colours it, and its progress
    /// stands in when the program sent none.
    private func updateStatus(session: TerminalSession, signals: ProgramSignalSnapshot, unverified: Set<String>) {
        refreshFallback(session: session, signals: signals)
        // An unverified wait stays visible, as no more than State unknown.
        var reported = signals.statuses
        for id in unverified {
            reported[id]?.state = .unknown; reported[id]?.kind = nil
        }
        status = Self.preferredStatus(reported) ?? (sawSignals ? nil : fallback)
        statusIsUnverified = !unverified.isEmpty && status?.state == .unknown
        if let metadata = signals.tabMetadata {
            if status == nil {
                status = metadata
            } else {
                status?.color = metadata.color
                status?.statusColor = metadata.statusColor
                if status?.title.isEmpty == true { status?.title = metadata.title }
            }
        }
        progress = signals.progress
        if progress == nil, let value = status?.progress {
            progress = ProgramProgress(state: .normal, value: value)
        }
    }

    /// Equal urgency prefers the smallest slot ID (main's empty ID first).
    /// Neither arrival/dictionary order nor kind changes that tie-break.
    nonisolated static func preferredStatus(_ statuses: [String: ProgramStatus]) -> ProgramStatus? {
        statuses.min {
            if $0.value.urgency != $1.value.urgency { return $0.value.urgency > $1.value.urgency }
            return $0.key < $1.key
        }?.value
    }

    private func refreshFallback(session: TerminalSession, signals: ProgramSignalSnapshot) {
        let hasReportedStatus = !signals.statuses.isEmpty
        let now = ProcessInfo.processInfo.systemUptime
        // Reuse the title's syscall path and cadence, including one trailing
        // read for a fast process/prompt transition. Never periodic polling.
        if now - lastProcessRead >= 0.4 {
            processRefresh?.cancel(); processRefresh = nil
            lastProcessRead = now
            let process = session.activeProcessName ?? ""
            // The same rule as a wait's, applied to the group's leader.
            if Self.isAgent(ForegroundProgram(members: [.init(name: process)]),
                            configured: ConfigurationStore.shared.configuration.agentProcesses) {
                if fallbackProcess != process {
                    fallback = ProgramStatus(state: .unknown, app: process)
                    if !hasReportedStatus { sawSignals = false }
                }
                fallbackProcess = process
            } else if fallbackProcess != nil {
                fallback?.state = .idle
                fallbackProcess = nil
            }
        } else if processRefresh == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.processRefresh = nil
                self.readOutput()
            }
            processRefresh = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 - (now - lastProcessRead), execute: work)
        }
        // Output (including prompt redraws), notifications and BEL do not
        // tell us whether an interactive agent is working or has finished.
        if fallback != nil, signals.hasShellIntegration, !signals.isCommandRunning, fallbackProcess == nil {
            let exit = signals.lastExitStatus
            fallback?.state = exit != nil && exit != 0 && exit != 130 ? .error : .idle
        }
    }

    func bell() {
        guard ConfigurationStore.shared.configuration.agentStatus,
              !visible, status != nil, !statusIsUnverified else { return }
        host?.taskNotifier.noteProgramAttention(kind: nil, in: host?.view.window)
    }

    func exited(_ exit: ProcessExit) {
        // The final OSC can precede EOF by less than the coalescing delay.
        // Read it before sealing the session against late UI callbacks.
        readOutput()
        sessionHasExited = true
        if let host { AgentDirectory.updateWaiting(host.taskNotifier.paneID, blocked: false) }
        host?.taskNotifier.setProgramBlocked(false)
        processRefresh?.cancel(); processRefresh = nil
        progress = nil; statusIsUnverified = false
        guard status != nil else { AgentDirectory.refresh(); return }
        // A clean process exit is a session end, not proof that its last
        // task succeeded. Preserve a reported completion or failure.
        if exit == .exited(code: 130) || exit == .signalled(signal: SIGINT) {
            status?.state = .idle
        } else if !exit.isCleanExit {
            status?.state = .error
        } else if status?.state != .done && status?.state != .error {
            status?.state = .idle
        }
        status?.kind = nil
        status?.progress = nil; progress = nil
        AgentDirectory.refresh()
    }
}

extension PaneAgents {
    struct InstallPaths {
        static let standard = InstallPaths(home: NSHomeDirectory(), homebrew: "/opt/homebrew")
        // A parent named bin or node_modules alone does not indicate an install.
        private let installedCommandDirectories: Set<String>
        private let globalNodeModuleRoots: [String]

        init(home: String, homebrew: String) {
            let home = home.lowercased()
            let homebrew = homebrew.lowercased()
            installedCommandDirectories = [
                homebrew + "/bin",
                "/usr/local/bin",
                home + "/.local/bin",
                home + "/.npm-global/bin",
                home + "/.bun/bin",
            ]
            globalNodeModuleRoots = [
                homebrew + "/lib/node_modules",
                "/usr/local/lib/node_modules",
                home + "/.npm-global/lib/node_modules",
                home + "/.bun/install/global/node_modules",
                home + "/.npm/_npx",
            ]
        }

        /// A known `bin`, or a `node_modules` path under `globalNodeModuleRoots`.
        /// A project checkout's `node_modules` is not an install.
        ///
        /// `.` and `..` are collapsed for every path. Symlinks are followed only
        /// when the path contains `node_modules`, so a prefix cannot be walked
        /// out of that directory. A bin entry is not statted: Homebrew's
        /// `/opt/homebrew/bin` name is often a link into Cellar or
        /// `lib/node_modules`, and the bin directory is what makes it an install.
        /// Statting every executable would block on a hung network volume.
        func isTrustedInstallPath(_ entry: String) -> Bool {
            let standardized = (entry as NSString).standardizingPath
            if isGlobalNodeModulesPath(standardized) { return true }
            let parent = (standardized as NSString).deletingLastPathComponent.lowercased()
            return installedCommandDirectories.contains(parent)
        }

        /// Homebrew, `/usr/local`, npm's global prefix, Bun's global install, and
        /// the npx cache. The home is this user's: another account's `~/.npm/_npx`
        /// is not this machine's cache. `entry` may still contain symlinks; this
        /// follows them, then folds case.
        private func isGlobalNodeModulesPath(_ entry: String) -> Bool {
            guard entry.split(separator: "/").contains("node_modules") else { return false }
            let path = (entry as NSString).resolvingSymlinksInPath.lowercased()
            return globalNodeModuleRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
    }
}
