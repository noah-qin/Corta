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
import CoreText
import Observation

/// The status rows for shell integration, directory history, recent hosts
/// and notification permission.
extension SettingsModel {
    // MARK: Shell integration

    /// Reflects `ShellIntegration`'s states as an icon,
    /// a sentence and the one action that changes it. Read from disk on
    /// every refresh rather than cached: unlike every other row on this
    /// page, the ground truth here is the shell's startup files — two for
    /// bash — which the user can edit outside Corta at any time.
    func refreshShellIntegrationStatus() {
        checkShellIntegration { _ in [] }
    }

    private func applyShellIntegrationStatus(_ status: ShellIntegrationStatus, path: String, needsUpdate: String) {
        switch status {
        case .notInstalled:
            shellIntegrationStatus = RowStatus(
                kind: .adjusted,
                message: L10n.text("settings.status.shellIntegrationNotInstalled"),
                actionTitle: L10n.text("settings.action.install"))
        case .conflicting(let name):
            shellIntegrationStatus = RowStatus(
                kind: .failed,
                message: L10n.format("settings.status.shellIntegrationConflict", name),
                actionTitle: L10n.text("settings.action.installAnyway"))
        case .installed:
            shellIntegrationStatus = RowStatus(
                kind: .adjusted,
                message: L10n.format(
                    "settings.status.shellIntegrationInstalled", path),
                actionTitle: L10n.text("settings.action.remove"))
        case .incomplete(let path):
            shellIntegrationStatus = RowStatus(
                kind: .failed,
                message: L10n.format("settings.status.shellIntegrationIncomplete", path))
        case .unreadable(let path):
            shellIntegrationStatus = RowStatus(
                kind: .failed,
                message: L10n.format("settings.status.shellIntegrationUnreadable", path))
        case .outdated:
            shellIntegrationStatus = RowStatus(
                kind: .adjusted,
                message: L10n.format(
                    "settings.status.shellIntegrationOutdated", needsUpdate),
                actionTitle: L10n.text("settings.action.update"),
                // Removing must not first require writing the new hooks in.
                secondaryActionTitle: L10n.text("settings.action.remove"))
        }
    }

    /// One dispatch point for the row's first button, whichever state put
    /// it there — Retry included, which repeats the action that failed.
    func toggleShellIntegration() {
        if let retry = shellIntegrationRetry {
            checkShellIntegration(retry)
            return
        }
        checkShellIntegration { integration in
            switch integration.status() {
            case .notInstalled, .conflicting, .outdated: integration.install()
            case .installed: integration.uninstall()
            case .unreadable, .incomplete: []
            }
        }
    }

    /// The second button, offered only beside Update.
    func removeShellIntegration() {
        checkShellIntegration { $0.uninstall() }
    }

    /// The longest the row waits for an action and the check after it. Each
    /// read is bounded already; this bounds the whole, writes included, so a
    /// startup file on a mount that stopped answering cannot leave the row
    /// busy for good.
    static let shellIntegrationTimeout: DispatchTimeInterval = .seconds(10)

    private struct ShellIntegrationOutcome: Sendable {
        let failures: [String]
        let status: ShellIntegrationStatus
        let path: String
        let needsUpdate: String
    }

    func checkShellIntegration(
        timeout: DispatchTimeInterval = SettingsModel.shellIntegrationTimeout,
        _ action: @escaping @Sendable (ShellIntegration) -> [String]
    ) {
        guard !isCheckingShellIntegration else { return }
        isCheckingShellIntegration = true
        PathProbe.run { [weak self] in
            let outcome = PathProbe.answer(timeout: timeout) {
                let integration = ShellIntegration.current
                let failures = action(integration)
                let status = integration.status()
                return ShellIntegrationOutcome(
                    failures: failures, status: status, path: integration.displayPath,
                    needsUpdate: status == .outdated ? integration.pathsNeedingUpdate : "")
            }
            Task { @MainActor [weak self] in
                self?.finishShellIntegrationCheck(outcome, action: action)
            }
        }
    }

    private func finishShellIntegrationCheck(
        _ outcome: ShellIntegrationOutcome?, action: @escaping @Sendable (ShellIntegration) -> [String]
    ) {
        isCheckingShellIntegration = false
        guard let outcome else {
            shellIntegrationRetry = action
            shellIntegrationStatus = RowStatus(
                kind: .failed, message: L10n.text("settings.status.shellIntegrationTimedOut"),
                actionTitle: L10n.text("settings.status.retry"))
            return
        }
        if outcome.failures.isEmpty {
            shellIntegrationRetry = nil
            applyShellIntegrationStatus(outcome.status, path: outcome.path, needsUpdate: outcome.needsUpdate)
        } else {
            shellIntegrationRetry = action
            shellIntegrationStatus = RowStatus(
                kind: .failed,
                message: L10n.format(
                    "settings.status.shellIntegrationWriteFailed", outcome.failures.joined(separator: ", ")),
                actionTitle: L10n.text("settings.status.retry"))
        }
    }

    // MARK: - Directory history

    /// How many directories `DirectoryHistoryStore` currently
    /// remembers, with a Clear action. Re-read on every refresh, same reason
    /// as `refreshShellIntegrationStatus`: this is app-managed state, not
    /// something this window owns a copy of.
    func refreshDirectoryHistoryStatus() {
        let store = DirectoryHistoryStore.shared
        let count = store.history.entries.count
        let canClear = store.isLoaded && count > 0 && !store.isClearing
            && !store.preservesNewerFile && !store.preservesUnreadableFile
        if let error = store.persistenceError {
            directoryHistoryStatus = RowStatus(
                kind: .failed, message: L10n.format("settings.status.writeFailed", error.localizedDescription),
                actionTitle: canClear ? L10n.text("settings.action.clear") : nil)
            return
        }
        directoryHistoryStatus = RowStatus(
            kind: .adjusted, message: L10n.format("settings.status.directoryHistoryCount", count),
            actionTitle: canClear ? L10n.text("settings.action.clear") : nil)
    }

    func clearDirectoryHistory() {
        let store = DirectoryHistoryStore.shared
        Task {
            await historyClear.request(
                title: L10n.text("settings.clearDirectories"),
                count: { L10n.format("settings.status.directoryHistoryCount", $0) },
                snapshot: { () -> [String: DirectoryHistory.Entry]? in
                    guard store.isLoaded, !store.isClearing, !store.preservesNewerFile,
                          !store.preservesUnreadableFile else { return nil }
                    return store.history.entries
                },
                clear: { [weak self] in
                    self?.directoryHistoryStatus.actionTitle = nil
                    await store.clear()
                },
                refresh: { [weak self] in self?.refreshDirectoryHistoryStatus() })
        }
    }

    // MARK: - Recent hosts

    /// How many hosts the connect dialogs remember, with a Clear action —
    /// app state like the directory history, re-read on every refresh.
    func refreshRecentHostsStatus() {
        let store = RecentHostsStore.shared
        let count = store.targets.count
        let canClear = store.isLoaded && count > 0 && !store.isClearing
            && !store.preservesNewerFile && !store.preservesUnreadableFile
        if let error = store.persistenceError {
            recentHostsStatus = RowStatus(
                kind: .failed, message: L10n.format("settings.status.writeFailed", error.localizedDescription),
                actionTitle: canClear ? L10n.text("settings.action.clear") : nil)
            return
        }
        recentHostsStatus = RowStatus(
            kind: .adjusted, message: L10n.format("settings.recentHosts.count", count),
            actionTitle: canClear ? L10n.text("settings.action.clear") : nil)
    }

    func clearRecentHosts() {
        let store = RecentHostsStore.shared
        Task {
            await historyClear.request(
                title: L10n.text("settings.clearHosts"),
                count: { L10n.format("settings.recentHosts.count", $0) },
                snapshot: { () -> [SSHTarget]? in
                    guard store.isLoaded, !store.isClearing, !store.preservesNewerFile,
                          !store.preservesUnreadableFile else { return nil }
                    return store.targets
                },
                clear: { [weak self] in
                    self?.recentHostsStatus.actionTitle = nil
                    await store.clear()
                },
                refresh: { [weak self] in self?.refreshRecentHostsStatus() })
        }
    }

    // MARK: - Notification permission

    /// Shown only when the setting is on *and* the system has been told not
    /// to deliver — the one combination in which the switch's position is
    /// not the truth.
    func refreshNotificationPermissionNotice() {
        let denied = TaskNotifier.permission == .denied
        guard denied, configuration.notifyOnLongTask || configuration.notifyFromPrograms else {
            notificationPermissionNotice = RowStatus()
            return
        }
        notificationPermissionNotice = RowStatus(
            kind: .failed, message: L10n.text("settings.status.notificationsDenied"),
            actionTitle: L10n.text("settings.status.openSystemSettings"))
    }

    func openSystemNotificationSettings() {
        TaskNotifier.openSystemNotificationSettings()
    }

    // MARK: - iOS Simulator CLI & AI rules

    var hasAnyInstalledAIRule: Bool {
        aiRuleStatuses.values.contains { status in
            status == .installed || status == .outdated || status == .malformed
        }
    }

    @discardableResult
    func refreshSimulatorAvailability() -> Bool {
        simulatorSocketRunning = CortaSocketServer.shared.isRunning
        simulatorCLIBundled = CortaSocketServer.bundledCLIBinDirectory() != nil
        return simulatorReady
    }

    func refreshSimulatorState() {
        refreshSimulatorAvailability()
        guard !isCheckingAIRules else { return }
        isCheckingAIRules = true
        let timeout = SettingsModel.shellIntegrationTimeout
        PathProbe.run { [weak self] in
            let statuses = PathProbe.answer(timeout: timeout) {
                let manager = AIRulesManager.current
                var map: [AIAgentKind: AIRuleStatus] = [:]
                for agent in AIAgentKind.allCases {
                    map[agent] = manager.status(for: agent)
                }
                return map
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingAIRules = false
                if let statuses {
                    self.aiRuleStatuses = statuses
                }
            }
        }
    }

    var simulatorReady: Bool {
        configuration.simulatorCLI && simulatorSocketRunning && simulatorCLIBundled
    }

    @discardableResult
    func setSimulatorCLI(_ enabled: Bool) -> Bool {
        set(\.simulatorCLI, enabled)
        guard configuration.simulatorCLI == enabled else { return false }
        if enabled {
            _ = CortaSocketServer.shared.start()
        } else {
            CortaSocketServer.shared.stop()
        }
        refreshSimulatorAvailability()
        return enabled ? simulatorReady : !simulatorSocketRunning
    }

    func installOrUpdateAIRules(
        _ agents: [AIAgentKind], operation: AIRuleOperation = AIRuleOperation(),
        completion: (@MainActor @Sendable (SimulatorRuleResult) -> Void)? = nil
    ) {
        guard !agents.isEmpty, !isCheckingAIRules else { return }
        isCheckingAIRules = true
        aiRulesNotice = RowStatus()
        let timeout = SettingsModel.shellIntegrationTimeout
        PathProbe.run { [weak self] in
            let batch = SimulatorRuleBatch(agents)
            let result = operation.answer(timeout: timeout) { batch.run($0) } ?? batch.result(timedOut: true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingAIRules = false
                if let statuses = result.statuses { self.aiRuleStatuses.merge(statuses) { _, fresh in fresh } }
                let ready = self.refreshSimulatorAvailability()
                self.aiRulesNotice = completion != nil && !ready && result.succeeded
                    ? RowStatus(kind: .failed, message: L10n.text("simulator.guide.unavailable"))
                    : result.notice
                completion?(result)
            }
        }
    }

    static func aiRuleRemovalFailure(for agent: AIAgentKind, detail: String) -> RowStatus {
        let message = L10n.format("simulator.aiRules.removeFailed", "~/" + agent.relativeFilePath)
        // A filesystem error can include the absolute path of the file or its symlink target.
        let safeDetail = detail.contains("/") ? "" : "\n" + detail
        return RowStatus(kind: .failed, message: message + safeDetail)
    }

    func removeAIRule(_ agent: AIAgentKind) {
        guard !isCheckingAIRules else { return }
        isCheckingAIRules = true
        aiRulesNotice = RowStatus()
        let timeout = SettingsModel.shellIntegrationTimeout
        PathProbe.run { [weak self] in
            let outcome = AIRuleOperation().answer(timeout: timeout) { manager in
                let failure = manager.remove(for: agent)
                var statuses: [AIAgentKind: AIRuleStatus] = [:]
                for item in AIAgentKind.allCases {
                    statuses[item] = manager.status(for: item)
                }
                return (failure, statuses)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingAIRules = false
                guard let (failure, statuses) = outcome else {
                    self.aiRulesNotice = Self.aiRuleRemovalFailure(
                        for: agent, detail: L10n.text("simulator.aiRules.timedOut"))
                    return
                }
                self.aiRuleStatuses = statuses
                if let failure {
                    self.aiRulesNotice = Self.aiRuleRemovalFailure(for: agent, detail: failure)
                } else {
                    self.aiRulesNotice = RowStatus(
                        kind: .adjusted,
                        message: L10n.format("simulator.aiRules.removedOne", agent.displayName))
                }
            }
        }
    }

    func removeAllAIRules() {
        guard !isCheckingAIRules else { return }
        isCheckingAIRules = true
        aiRulesNotice = RowStatus()
        let timeout = SettingsModel.shellIntegrationTimeout
        PathProbe.run { [weak self] in
            let outcome = AIRuleOperation().answer(timeout: timeout) { manager in
                let failures = manager.removeAll()
                var statuses: [AIAgentKind: AIRuleStatus] = [:]
                for item in AIAgentKind.allCases {
                    statuses[item] = manager.status(for: item)
                }
                return (failures, statuses)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCheckingAIRules = false
                guard let (failures, statuses) = outcome else {
                    self.aiRulesNotice = RowStatus(
                        kind: .failed,
                        message: L10n.text("simulator.aiRules.timedOut"))
                    return
                }
                self.aiRuleStatuses = statuses
                if failures.isEmpty {
                    self.aiRulesNotice = RowStatus(
                        kind: .adjusted,
                        message: L10n.text("simulator.aiRules.removedAll"))
                } else {
                    self.aiRulesNotice = RowStatus(
                        kind: .failed,
                        message: L10n.format("simulator.aiRules.removeFailed", failures.joined(separator: ", ")))
                }
            }
        }
    }
}

/// A sheet can outlive the data it describes. Recheck the whole selection,
/// including same-count replacements, before starting the store's deletion.
@MainActor
final class HistoryClearConfirmation {
    private var pending = false

    func request<Items: Collection & Equatable>(
        title: String, count: (Int) -> String, snapshot: @escaping () -> Items?,
        clear: @MainActor () async -> Void, refresh: () -> Void,
        confirm: @MainActor (String, String) async -> Bool = HistoryClearConfirmation.confirm
    ) async {
        guard !pending else { return }
        pending = true
        defer {
            pending = false
            refresh()
        }
        guard let items = snapshot(), !items.isEmpty,
              await confirm(title, count(items.count)), snapshot() == items else { return }
        await clear()
    }

    private static func confirm(title: String, count: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = count
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.addButton(withTitle: L10n.text("settings.action.clear")).hasDestructiveAction = true
        return await withCheckedContinuation { continuation in
            alert.present(for: NSApp.keyWindow) { response in
                continuation.resume(returning: response == .alertSecondButtonReturn)
            }
        }
    }
}
