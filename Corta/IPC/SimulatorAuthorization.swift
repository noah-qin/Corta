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
import CortaIPC
import CortaTerminal

/// Each opted-in shell starts with device discovery only. The setting is
/// the ceiling. Nothing here is saved with a window or copied to a split.
@MainActor
final class SimulatorAuthorization {
    enum Purpose: CaseIterable {
        case capture, input, install, shutdown

        var title: String {
            switch self {
            case .capture: L10n.text("simulator.settings.capture")
            case .input: L10n.text("simulator.settings.input")
            case .install: L10n.text("simulator.settings.install")
            case .shutdown: L10n.text("simulator.settings.shutdown")
            }
        }

        func permitted(by config: Configuration) -> Bool {
            guard config.simulatorCLI else { return false }
            switch self {
            case .capture: return config.simulatorCLICapture
            case .input: return config.simulatorCLIInput
            case .install: return config.simulatorCLIInstall && config.simulatorCLIInput
            case .shutdown: return config.simulatorCLIShutdown
            }
        }
    }

    typealias Instant = ContinuousClock.Instant
    private(set) var paneID = UUID()
    private(set) var deadline: Instant?
    private var purposes: Set<Purpose> = []
    private var expiry: Task<Void, Never>?

    func active(at now: Instant = .now) -> Set<Purpose> {
        guard let deadline, deadline > now else { return [] }
        return purposes
    }

    func effective(_ config: Configuration, at now: Instant = .now) -> Configuration {
        var limited = config
        let allowed = active(at: now).filter { $0.permitted(by: config) }
        limited.simulatorCLICapture = allowed.contains(.capture)
        limited.simulatorCLIInput = allowed.contains(.input)
        limited.simulatorCLIInstall = allowed.contains(.install) && limited.simulatorCLIInput
        limited.simulatorCLIShutdown = allowed.contains(.shutdown)
        return limited
    }

    func grant(_ selection: Set<Purpose>, configuration: Configuration, now: Instant = .now) {
        var approved = selection.filter { $0.permitted(by: configuration) }
        if !approved.contains(.input) { approved.remove(.install) }
        replace(with: approved, until: now.advanced(by: .seconds(900)))
    }

    /// Tightening settings removes grant bits immediately. Re-enabling a
    /// setting can never resurrect an old grant or extend its lifetime.
    func restrict(to configuration: Configuration) {
        guard let deadline else { return }
        let limited = active().filter { $0.permitted(by: configuration) }
        if limited != purposes { replace(with: limited, until: deadline) }
    }

    func revoke() { replace(with: [], until: .now) }

    func reset() {
        if purposes.contains(.capture) { SimulatorRecordings.shared.withdrawCapture(pane: paneID.uuidString) }
        expiry?.cancel()
        expiry = nil
        purposes = []
        deadline = nil
        CortaSocketServer.shared.revoke(paneID: paneID.uuidString)
        paneID = UUID()
    }

    private func replace(with selected: Set<Purpose>, until end: Instant) {
        let expired = deadline.map { $0 <= .now } == true
        let lostAccess = !purposes.isSubset(of: selected) || expired
        if purposes.contains(.capture), expired || !selected.contains(.capture) {
            // Freeze the authorized bytes before returning to the event loop. Stopping
            // the native recorder and receiving its final samples are asynchronous.
            SimulatorRecordings.shared.withdrawCapture(pane: paneID.uuidString)
        }
        expiry?.cancel()
        expiry = nil
        purposes = selected
        deadline = selected.isEmpty ? nil : end
        if lostAccess { CortaSocketServer.shared.revoke(paneID: paneID.uuidString, keepingToken: true) }
        guard !selected.isEmpty else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard !Task.isCancelled, self?.deadline == end else { return }
            self?.revoke()
        }
    }
}

extension AppDelegate {
    @objc func manageSimulatorPermissions(_ sender: Any?) {
        guard let window = NSApp.keyWindow, let pane = window.terminalSplit?.focusedPane,
            !pane.isPrivate, !pane.didTeardown else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text("privacy.simulator")
        let configuration = ConfigurationStore.shared.configuration
        let identity = pane.ipcPaneID
        guard configuration.simulatorCLI, CortaSocketServer.shared.hasToken(paneID: identity.uuidString),
            let session = pane.session, !session.isStopped, session.pty.exitStatus == nil else {
            alert.informativeText = L10n.text("privacy.simulator.disabled")
            alert.addButton(withTitle: L10n.text("common.close"))
            alert.beginSheetModal(for: window)
            return
        }
        let authorization = pane.simulatorAuthorization
        let active = authorization.active()
        alert.informativeText = L10n.text("privacy.simulator.scope")
        if !active.isEmpty, let deadline = authorization.deadline {
            let seconds = Int(ContinuousClock.now.duration(to: deadline).components.seconds)
            alert.informativeText += "\n" + L10n.format("privacy.simulator.remaining", max(1, (seconds + 59) / 60))
        }
        let choices = SimulatorPermissionChoices(configuration: configuration, active: active)
        alert.accessoryView = choices
        let allow = alert.addButton(withTitle: L10n.text("privacy.simulator.grant"))
        allow.isEnabled = !choices.selection.isEmpty
        choices.onChange = { [weak allow] selected in allow?.isEnabled = selected }
        alert.addButton(withTitle: L10n.text("privacy.simulator.revoke")).isEnabled = !active.isEmpty
        alert.addButton(withTitle: L10n.text("common.cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak pane, weak window] response in
            guard let pane, let window, pane.ipcPaneID == identity, !pane.didTeardown,
                pane.session === session, !session.isStopped, session.pty.exitStatus == nil,
                window.terminalSplit?.focusedPane === pane,
                CortaSocketServer.shared.hasToken(paneID: identity.uuidString) else { return }
            switch response {
            case .alertFirstButtonReturn:
                authorization.grant(choices.selection, configuration: ConfigurationStore.shared.configuration)
            case .alertSecondButtonReturn: authorization.revoke()
            default: return
            }
        }
    }
}

private final class SimulatorPermissionChoices: NSStackView {
    typealias Purpose = SimulatorAuthorization.Purpose
    private var buttons: [Purpose: NSButton] = [:]
    private let canInstall: Bool
    var onChange: ((Bool) -> Void)?

    init(configuration: Configuration, active: Set<Purpose>) {
        canInstall = Purpose.install.permitted(by: configuration)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        for purpose in Purpose.allCases {
            let button = NSButton(checkboxWithTitle: purpose.title, target: self, action: #selector(updateInstall))
            button.isEnabled = purpose.permitted(by: configuration)
            button.state = active.contains(purpose) ? .on : .off
            buttons[purpose] = button
            addArrangedSubview(button)
        }
        updateInstall()
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) { nil }

    var selection: Set<Purpose> {
        Set(buttons.compactMap { $0.value.isEnabled && $0.value.state == .on ? $0.key : nil })
    }

    @objc private func updateInstall() {
        let enabled = canInstall && buttons[.input]?.state == .on
        buttons[.install]?.isEnabled = enabled
        if !enabled { buttons[.install]?.state = .off }
        onChange?(!selection.isEmpty)
    }
}

extension CortaIPCRouter {
    static func targetPane(paneID: String) -> TerminalPaneViewController? {
        guard let app = NSApp.delegate as? AppDelegate else { return nil }
        for controller in app.terminalWindowControllers where !controller.isPrivate {
            for tab in controller.tabs {
                if let source = tab.split.panes.first(where: { $0.spawnOrigin.paneID == paneID }),
                    !source.didTeardown, let session = source.session, !session.isStopped,
                    session.pty.exitStatus == nil { return source }
            }
        }
        return nil
    }

    static func authorized(
        _ action: CortaIPCAction, _ params: CortaIPCParams, source: TerminalPaneViewController
    ) throws -> Configuration {
        let permissions = source.simulatorAuthorization.effective(ConfigurationStore.shared.configuration)
        guard permissions.simulatorCLI, allows(action, params, configuration: permissions) else {
            throw CortaIPCError(code: "PERMISSION_DENIED",
                message: "Check Simulator settings and grant this pane access from the Shell menu.")
        }
        return permissions
    }
}
