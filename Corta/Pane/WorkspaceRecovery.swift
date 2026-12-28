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

/// A panel and a background start belong to one specific leaf. The
/// generation also changes when a chooser is cancelled or a pane moves.
@MainActor
final class WorkspaceRecovery {
    struct Target {
        fileprivate let generation: UUID
        fileprivate weak var tab: TerminalTab?
        fileprivate weak var controller: TerminalWindowController?
        fileprivate weak var pane: TerminalPaneViewController?

        func accepts(_ host: TerminalPaneViewController) -> Bool {
            guard let tab, let controller else { return false }
            return pane === host && generation == host.workspaceRecovery.generation
                && !host.didTeardown && host.pendingWorkspaceStart != nil
                && host.session == nil && host.splitController?.tab === tab
                && tab.controller === controller && controller.tabs.contains(where: { $0 === tab })
        }
    }

    /// Capture the request on the main actor, leaving the check and the
    /// potentially blocking creation of the child on the bounded queue.
    typealias Start = (TerminalSize, String?, Preset?, Configuration) async -> Result<PaneSpawn.Started, PTYError>?
    private var customStart: Start?
    var start: Start {
        get {
            if let customStart { return customStart }
            let slot = pane?.pendingWorkspaceStart
            let origin = pane?.spawnOrigin ?? .detached
            return { size, path, chosen, configuration in
                await PaneSpawn.startRestored(
                    size: size, directory: path, directoryChecked: false, configuration: configuration,
                    preset: chosen, strictDirectory: chosen == nil, exactPreset: chosen != nil,
                    requireResolvedDirectory: chosen == nil && slot?.isMapped == true && path == slot?.directory,
                    origin: origin)
            }
        }
        set { customStart = newValue }
    }

    private weak var pane: TerminalPaneViewController?
    private(set) var card: WorkspacePaneCard?
    private var generation = UUID()
    private var failedPath: String?
    private var notice: String?

    init(_ pane: TerminalPaneViewController) { self.pane = pane }

    func target() -> Target {
        generation = UUID()
        let tab = pane?.splitController?.tab
        return Target(generation: generation, tab: tab, controller: tab?.controller, pane: pane)
    }

    func invalidate() {
        generation = UUID()
        guard let pane, pane.pendingWorkspaceStart != nil else { return }
        pane.cancelWorkspaceStart()
        if !pane.didTeardown { show() }
    }

    func dismiss() {
        generation = UUID()
        card?.removeFromSuperview()
        card = nil
        if let pane, !pane.didTeardown { pane.paneHeader.refresh() }
        failedPath = nil
        notice = nil
    }

    func failed(path: String?, error: PTYError) {
        failedPath = path
        notice = path == nil ? L10n.text("workspace.failed") : Self.reason(for: error)
        show()
    }

    static func reason(for error: PTYError) -> String {
        switch error {
        case .spawnFailed(code: ENOENT), .spawnFailed(code: ENOTDIR): L10n.text("workspace.missing")
        case .spawnFailed(code: EACCES), .spawnFailed(code: EPERM): L10n.text("workspace.denied")
        case .spawnFailed(code: ETIMEDOUT): L10n.text("workspace.timeout")
        default: L10n.text("workspace.failed")
        }
    }

    func show(starting: Bool = false) {
        guard let pane, !pane.didTeardown, let intent = pane.pendingWorkspaceStart else { return }
        let previous = card
        let card = previous ?? WorkspacePaneCard(pane: pane)
        if previous == nil {
            self.card = card
            pane.focus.installViews(in: pane.view)
            // Dim the inactive pane's canvas without washing out its glass controls.
            pane.view.addSubview(card, positioned: .above, relativeTo: pane.focus.dimView)
            pane.paneHeader.isHidden = !pane.showsHeader
            pane.view.addSubview(pane.paneHeader)
        }
        if starting {
            card.update(
                .init(symbol: "hourglass", tint: .secondaryLabelColor, title: L10n.text("workspace.starting"),
                      body: L10n.text("workspace.waiting"), details: nil),
                actions: [.init(title: L10n.text("common.cancel"), identifier: "cancelStart") { [weak self] in
                    self?.invalidate()
                }])
        } else if let failedPath {
            directoryCard(card, path: failedPath, intent: intent)
        } else {
            switch intent.kind {
            case .local:
                if let path = intent.directory {
                    directoryCard(card, path: path, intent: intent) } else { folderChoice(card)
                }
            case .remote: manualCard(card, remote: true, fallback: intent.directory)
            case .preset: manualCard(card, remote: false, fallback: intent.directory)
            case .chooseDirectory: folderChoice(card)
            }
        }
    }

    /// No target exists to retry. Only a fresh, explicit choice can run.
    private func folderChoice(_ card: WorkspacePaneCard) {
        card.update(
            .init(symbol: "folder.badge.questionmark", tint: .systemOrange,
                  title: L10n.text("workspace.unavailable"), body: L10n.text("workspace.waitForFolder"), details: nil),
            actions: [
                .init(title: L10n.text("workspace.chooseFolder"), identifier: "chooseFolder") { [weak self] in
                    self?.chooseFolder()
                },
            ])
    }

    private func directoryCard(_ card: WorkspacePaneCard, path: String, intent: WorkspacePaneStart) {
        let description = notice ?? L10n.text("workspace.retryNote")
        var actions: [WorkspacePaneCard.Action] = [
            .init(title: L10n.text("workspace.retry"), identifier: "retry") { [weak pane] in
                pane?.startWorkspaceShell(in: path)
            },
            .init(title: L10n.text("workspace.chooseFolder"), identifier: "chooseFolder") { [weak self] in
                self?.chooseFolder()
            },
            .init(title: L10n.text("workspace.homeOnce"), identifier: "homeOnce") { [weak pane] in
                pane?.startWorkspaceShell(in: NSHomeDirectory(), oneTimeOverride: true)
            },
        ]
        // A remote or preset slot whose local fallback failed still has to
        // offer the original choice. The directory card is the recovery
        // path, not a replacement for Connect or Choose Preset.
        switch intent.kind {
        case .remote:
            actions.append(.init(title: L10n.text("workspace.connect"), identifier: "connect") { [weak self] in
                self?.connect()
            })
        case .preset:
            actions.append(.init(title: L10n.text("workspace.choosePreset"), identifier: "preset") { [weak self] in
                self?.choosePreset()
            })
        case .local, .chooseDirectory:
            break
        }
        card.update(
            .init(symbol: "folder.badge.questionmark", tint: .secondaryLabelColor,
                  title: L10n.text("workspace.unavailable"), body: description, details: path),
            actions: actions)
    }

    private func manualCard(_ card: WorkspacePaneCard, remote: Bool, fallback: String?) {
        let title = L10n.text(remote ? "workspace.remote" : "workspace.preset")
        let primary = L10n.text(remote ? "workspace.connect" : "workspace.choosePreset")
        let note = notice ?? L10n.text(remote ? "workspace.remoteNote" : "workspace.presetNote")
        let path = fallback ?? NSHomeDirectory()
        let display = fallback.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L10n.text("workspace.home")
        card.update(
            .init(symbol: remote ? "network" : "terminal", tint: .secondaryLabelColor,
                  title: title, body: note, details: path),
            localTarget: display,
            actions: [
                .init(title: primary, identifier: remote ? "connect" : "preset") { [weak self] in
                    if remote { self?.connect() } else { self?.choosePreset() }
                },
                .init(title: L10n.text("workspace.local"), identifier: "local",
                      fullTitle: L10n.format("workspace.openLocal", display)) { [weak pane] in
                    pane?.startWorkspaceShell(in: path)
                },
            ])
    }

    private func chooseFolder() {
        guard let window = pane?.view.window, window.attachedSheet == nil else {
            NSSound.beep()
            return
        }
        let target = target()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak pane] response in
            guard response == .OK, let path = panel.url?.path, let pane, target.accepts(pane) else { return }
            pane.startWorkspaceShell(in: path)
        }
    }

    private func connect() {
        guard let window = pane?.view.window, window.attachedSheet == nil else {
            NSSound.beep()
            return
        }
        let target = target()
        guard RemoteConnectController.shared.chooseConnection(in: window, selection: { [weak pane] preset in
            guard let pane, target.accepts(pane) else { return }
            pane.startWorkspacePreset(preset)
        }) else {
            NSSound.beep()
            return
        }
    }

    private func choosePreset() {
        guard let window = pane?.view.window, window.attachedSheet == nil else {
            NSSound.beep()
            return
        }
        let options = ConfigurationStore.shared.configuration.presets.filter(\.isUsable)
        let target = target()
        let alert = NSAlert()
        alert.messageText = L10n.text("workspace.preset")
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 28))
        if !options.isEmpty {
            menu.addItems(withTitles: options.map(\.name))
            menu.setAccessibilityLabel(alert.messageText)
            alert.accessoryView = menu
            alert.addButton(withTitle: L10n.text("workspace.start"))
        } else {
            alert.informativeText = L10n.text("workspace.emptyPresets")
        }
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.present(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, options.indices.contains(menu.indexOfSelectedItem)
            else { return }
            self?.confirm(options[menu.indexOfSelectedItem], target: target)
        }
    }

    func confirm(_ preset: Preset, target: Target) {
        guard let pane, target.accepts(pane) else { return }
        guard preset.isUsable, ConfigurationStore.shared.configuration.presets.contains(preset) else {
            notice = L10n.text("workspace.changed")
            show()
            return
        }
        pane.startWorkspacePreset(preset)
    }
}

extension TerminalPaneViewController {
    func invalidateWorkspaceChoice() {
        if pendingWorkspaceStart != nil { workspaceRecovery.invalidate() }
    }

    var workspaceLocation: String {
        guard let split = splitController, let tab = split.tab, let controller = tab.controller,
            let tabIndex = controller.tabs.firstIndex(where: { $0 === tab }) else { return "" }
        let ordered = split.panesInLayoutOrder
        let counts = Dictionary(
            ordered.compactMap { $0.pendingWorkspaceStart?.kind }.map { ($0, 1) }, uniquingKeysWith: +)
        let name = controller.workspaceID.flatMap { controller.workspaceCoordinator?.snapshot[$0]?.name }
        let index = ordered.firstIndex { $0 === self } ?? 0
        return workspaceLocation(
            workspaceName: name, tabTitle: tab.customTitle, tabIndex: tabIndex,
            paneIndex: index, sameKindCount: pendingWorkspaceStart.map { counts[$0.kind] ?? 0 } ?? 0)
    }

    func workspaceLocation(
        workspaceName: String?, tabTitle: String?, tabIndex: Int, paneIndex: Int, sameKindCount: Int
    ) -> String {
        let tabName = tabTitle ?? L10n.format("workspace.tab", tabIndex + 1)
        let index = paneIndex + 1
        var parts = [workspaceName, tabName].compactMap { $0 }
        var child = viewIfLoaded
        var horizontal = [Bool]()
        var vertical = [Bool]()
        while let current = child, let parent = current.superview as? NSSplitView {
            let first = parent.subviews.first === current
            if parent.isVertical {
                horizontal.insert(first, at: 0)
            } else {
                vertical.insert(first, at: 0)
            }
            child = parent
        }
        let position: String
        if horizontal.count == 1, vertical.count == 1 {
            let left = horizontal[0]
            if vertical[0] {
                position = L10n.text(left ? "workspace.topLeft" : "workspace.topRight")
            } else {
                position = L10n.text(left ? "workspace.bottomLeft" : "workspace.bottomRight")
            }
        } else {
            let rows = vertical.map { L10n.text($0 ? "workspace.top" : "workspace.bottom") }
            let columns = horizontal.map { L10n.text($0 ? "workspace.left" : "workspace.right") }
            position = (rows + columns).joined(separator: " ")
        }
        if !position.isEmpty { parts.append(position) }
        if position.isEmpty || sameKindCount > 1 { parts.append(L10n.format("workspace.pane", index)) }
        return parts.joined(separator: " › ")
    }
}

extension SplitViewController {
    func refreshWorkspaceCards() {
        guard let tab, let controller = tab.controller,
            let tabIndex = controller.tabs.firstIndex(where: { $0 === tab }) else { return }
        let pending = panes.contains { $0.pendingWorkspaceStart != nil }
        guard pending else { return }
        let ordered = panesInLayoutOrder
        let counts = Dictionary(
            ordered.compactMap { $0.pendingWorkspaceStart?.kind }.map { ($0, 1) }, uniquingKeysWith: +)
        let workspaceName = controller.workspaceID.flatMap { controller.workspaceCoordinator?.snapshot[$0]?.name }
        for (index, pane) in ordered.enumerated() {
            guard let kind = pane.pendingWorkspaceStart?.kind, let card = pane.workspaceRecovery.card else { continue }
            let location = pane.workspaceLocation(
                workspaceName: workspaceName, tabTitle: tab.customTitle, tabIndex: tabIndex,
                paneIndex: index, sameKindCount: counts[kind] ?? 0)
            card.refreshLocation(name: location)
        }
    }
}

extension TerminalWindowController {
    func refreshWorkspaceCards() {
        for tab in tabs { tab.split.refreshWorkspaceCards() }
    }
}
