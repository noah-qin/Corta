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
import Darwin

enum AgentPaneTargets {
    static func candidates(
        in window: TerminalWindowController, excluding source: TerminalPaneViewController,
        configured: String, read: @MainActor (TerminalPaneViewController) -> ForegroundProgram? = readProgram
    ) -> [TerminalPaneViewController] {
        window.tabs.flatMap { $0.split.panes }.filter { pane in
            !source.isPrivate && !pane.isPrivate && pane !== source && isEligible(read(pane), configured: configured)
        }
    }

    /// Several agents often share a tab name or a checkout. Use the same
    /// spatial label in the picker and confirmation, never as the identity.
    static func pickerTargets(for candidates: [TerminalPaneViewController]) -> [CommandPaletteModel.AgentPaneTarget] {
        let visible = candidates.filter { !$0.isPrivate && $0.splitController?.tab?.controller?.isPrivate == false }
        return visible.map { pane in
            var title = pane.windowTitle.notificationTitle
            if visible.count > 1 {
                let location = AgentDirectory.breadcrumb(for: pane, forFailure: true)
                title = pane.splitController?.tab?.customTitle == nil ? location + " · " + title : location
            }
            return .init(id: pane.taskNotifier.paneID, title: title)
        }
    }

    static func pick(
        _ targets: [CommandPaletteModel.AgentPaneTarget], in window: NSWindow,
        onPick: @escaping (UUID) -> Void
    ) {
        if targets.count == 1 {
            onPick(targets[0].id)
        } else if !targets.isEmpty {
            CommandPaletteController.shared.pickAgentPane(targets, in: window, onPick: onPick)
        }
    }

    static func resolve(
        _ id: UUID, sessionID: UUID, in window: TerminalWindowController, configured: String,
        read: @MainActor (TerminalPaneViewController) -> ForegroundProgram? = readProgram
    ) -> TerminalPaneViewController? {
        guard let pane = window.tabs.lazy.flatMap({ $0.split.panes }).first(where: {
            $0.taskNotifier.paneID == id
        }), !pane.isPrivate, pane.session?.id == sessionID, isEligible(read(pane), configured: configured)
        else { return nil }
        return pane
    }

    private static func readProgram(_ pane: TerminalPaneViewController) -> ForegroundProgram? {
        guard !pane.didTeardown, pane.isOperable, let session = pane.session, !session.isStopped else {
            return nil
        }
        return session.foregroundProgram
    }

    private static func isEligible(_ program: ForegroundProgram?, configured: String) -> Bool {
        guard let program, !program.members.contains(where: {
            PaneRemoteState.isRemoteLauncher(executable: $0.name)
        }) else { return false }
        return PaneAgents.isAgent(program, configured: configured)
    }
}

extension PaneCommands {
    @objc func sendSelectionToAgent(_: Any?) {
        guard let host, !host.isPrivate, host.isOperable, let session = host.session, host.selection != nil
        else { return }
        let grid = session.snapshot()
        host.pointer.dropSelectionIfRewritten(in: grid)
        guard let selection = host.selection else { return }
        let range = host.pointer.selectionRange(for: selection, in: grid)
        let hostName: String?
        let directory: String?
        switch host.remote.state {
        case .local:
            hostName = Self.localSelectionHost()
            directory = session.currentDirectory
        case .remote(let name, let path, _):
            (hostName, directory) = (name, path)
        case .connected(let target, let path):
            (hostName, directory) = (target, path)
        case .remoteUnknown, .unknown:
            (hostName, directory) = (nil, nil)
        }
        sendToAgent(grid: grid, range: range, hostName: hostName, directory: directory)
    }

    /// A selection only needs the local kernel name. Resolving a network
    /// name through NSHost can stall the main thread when DNS is slow.
    nonisolated static func localSelectionHost() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        guard gethostname(&buffer, buffer.count - 1) == 0, buffer[0] != 0 else { return nil }
        return buffer.withUnsafeBufferPointer { bytes in
            bytes.baseAddress.flatMap { String(validatingCString: $0) }
        }
    }

    @objc func sendCommandOutputToAgent(_: Any?) {
        sendCommandOutputToAgent(for: host?.effectiveCommand)
    }

    func sendCommandOutputToAgent(for record: CommandRecord?) {
        guard let host, !host.isPrivate, host.isOperable, let session = host.session else { return }
        let grid = session.snapshot()
        guard let record, !grid.isAlternateScreenActive,
            let range = PaneShellIntegration.commandOutputRange(grid: grid, record: record)
        else {
            showMissingCommandOutput()
            return
        }
        sendToAgent(
            grid: grid, range: range, hostName: record.host,
            directory: record.host == nil ? record.workingDirectory : nil, record: record)
    }

    private func showMissingCommandOutput() {
        let integrated = host?.session?.hasShellIntegration == true
        host?.terminalView?.showToast(
            L10n.text(integrated ? "toast.noCommandOutput" : "toast.noShellIntegration"), kind: .warning)
    }

    private func sendToAgent(
        grid: Grid, range: SelectionRange, hostName: String?, directory: String?, record: CommandRecord? = nil
    ) {
        prepareAgentTransfer(needsOutput: record != nil) { paneName in
            AgentPanePayload.make(
                range: range, in: grid, paneName: paneName, host: hostName, directory: directory,
                command: PaneShellIntegration.commandLineText(grid: grid, record: record),
                exitStatus: record?.exitStatus)
        }
    }

    /// The diagnostics sheet already masked and displayed this excerpt.
    /// Never add the full command line, output, host or working directory.
    func offerDiagnosticToAgent(
        _ entry: FailureDiagnostics.Entry, status: Int, isCurrent: @escaping @MainActor () -> Bool
    ) {
        prepareAgentTransfer(needsOutput: true, isCurrent: isCurrent) { paneName in
            entry.agentPayload(paneName: paneName, status: status)
        }
    }

    private func prepareAgentTransfer(
        needsOutput: Bool, isCurrent: @escaping @MainActor () -> Bool = { true },
        makePayload: @escaping @Sendable (String) -> AgentPanePayload?
    ) {
        guard let source = host as? TerminalPaneViewController, !source.isPrivate, isCurrent(),
            let sourceSession = source.session?.id,
            let window = source.splitController?.tab?.controller
        else { return }
        let configured = ConfigurationStore.shared.configuration.agentProcesses
        let candidates = AgentPaneTargets.candidates(in: window, excluding: source, configured: configured)
        guard !candidates.isEmpty else {
            source.terminalView?.showToast(L10n.text("toast.noAgentPane"), kind: .warning)
            return
        }

        let targets = AgentPaneTargets.pickerTargets(for: candidates)
        let sessions = Dictionary(uniqueKeysWithValues: candidates.compactMap { pane in
            pane.session.map { (pane.taskNotifier.paneID, $0.id) }
        })
        let paneName = source.windowTitle.notificationTitle
        largeTextTask?.cancel()
        largeTextTaskGeneration &+= 1
        let generation = largeTextTaskGeneration
        largeTextTask = Task.detached(priority: .userInitiated) { [weak self, weak window] in
            let payload = makePayload(paneName)
            await MainActor.run {
                guard let self, self.largeTextTaskGeneration == generation else { return }
                self.largeTextTask = nil
                guard !Task.isCancelled, let window, let hostWindow = window.window,
                    self.hasAgentSource(in: window, sessionID: sourceSession, generation: generation), isCurrent()
                else { return }
                guard let payload else {
                    if needsOutput { self.showMissingCommandOutput() }
                    return
                }
                AgentPaneTargets.pick(targets, in: hostWindow) { [weak self, weak window] id in
                    guard let self, let window, let parent = window.window, let sessionID = sessions[id],
                        let target = targets.first(where: { $0.id == id })?.title,
                        self.hasAgentSource(in: window, sessionID: sourceSession, generation: generation),
                        isCurrent()
                    else { return }
                    AgentPanePreview.present(payload, to: target, in: parent) { [weak self, weak window] text, name in
                        guard let self, let window,
                            self.hasAgentSource(in: window, sessionID: sourceSession, generation: generation),
                            isCurrent()
                        else { return }
                        self.deliver(text, from: name, to: id, sessionID: sessionID, in: window)
                    }
                }
            }
        }
    }

    func hasAgentSource(in window: TerminalWindowController, sessionID: UUID, generation: Int) -> Bool {
        guard let source = host as? TerminalPaneViewController else { return false }
        return !source.isPrivate && largeTextTaskGeneration == generation && !source.didTeardown && source.isOperable
            && source.session?.id == sessionID && source.session?.isStopped == false
            && source.splitController?.tab?.controller === window
    }

    private func deliver(
        _ text: String, from sourceName: String, to id: UUID, sessionID: UUID, in window: TerminalWindowController
    ) {
        let configured = ConfigurationStore.shared.configuration.agentProcesses
        guard let target = AgentPaneTargets.resolve(id, sessionID: sessionID, in: window, configured: configured),
            target.composer.offer(text)
        else {
            host?.terminalView?.showToast(L10n.text("toast.agentPaneUnavailable"), kind: .warning)
            return
        }
        AgentDirectory.focus(target)
        // Selecting the tab puts focus on the terminal. Return it to the draft.
        target.composer.show()
        target.terminalView?.showToast(
            L10n.format("toast.agentPaneAdded", text.utf8.count, sourceName))
    }
}
