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
import UserNotifications

/// A notification when a long-running command finishes.
///
/// With shell integration, OSC 133 marks give the real start, end and exit
/// status. Without it a heuristic fails quiet: a task starts at Return and
/// ends after `idleGrace` of silence — a mid-run pause notifies early,
/// which is why the feature is off by default.
///
/// Nothing is posted below the threshold or while its tab is in front of the
/// key window. Only the foreground process can name the task. The grid
/// holds tokens and mistyped passwords (`SECURITY.md` §5).
@MainActor
final class TaskNotifier {
    /// How long output must be quiet before the task counts as finished.
    nonisolated private static let idleGrace: TimeInterval = 1.5

    private var startedAt: Date?
    /// `startedAt` on the reader's clock, so the quiet period can be measured
    /// against `lastOutputUptimeNanoseconds`.
    private var startedUptime: UInt64 = 0
    private var idleTimer: Timer?
    /// When the pane's reader last parsed output (`OutputWakeGate`), read
    /// when the idle timer fires. Output no longer reaches the main actor per
    /// batch, and not at all while a hidden pane's frames are paused, so the
    /// timer asks the reader's clock rather than being restarted by output.
    var lastOutputUptimeNanoseconds: () -> UInt64 = { 0 }
    /// Set at the first OSC 133 boundary; the heuristic then switches off.
    private var usesShellIntegration = false
    /// Detects starts as edges, not per output batch.
    private var wasCommandRunning = false
    /// Nil while long-task notifications are off.
    var taskThreshold: () -> TimeInterval? = {
        let configuration = ConfigurationStore.shared.configuration
        return configuration.notifyOnLongTask ? configuration.notificationThreshold : nil
    }
    /// Kernel process name only. Never read the command line or OSC title.
    var foregroundProcessName: () -> String? = { nil }
    private var nameTimer: Timer?
    private var taskName: String?
    /// Tests intercept the request without asking for notification permission.
    var taskDelivery: ((UNNotificationRequest) -> Void)?
    /// Checked for key status.
    private weak var window: NSWindow?
    /// Whether the pane's tab is the one its window shows.
    var tabInFront: () -> Bool = { true }
    /// The notice's title, set by the pane: what Corta knows of it, never
    /// the window title, which an OSC 0/2 sequence sets
    /// (`PaneWindowTitle.notificationTitle`).
    var title: () -> String = { "Corta" }
    /// Which pane posted, for the click. A command id alone named no pane:
    /// every session numbers its commands from zero, so two panes of one
    /// window had the same ids and the click landed on the first.
    let paneID = UUID()
    /// Which of the pane's sessions the command ran in; a pane that
    /// restarted numbers its commands from zero again. Set by the pane.
    var sessionGeneration = 0
    private static var didRequestAuthorization = false
    var programPending: DesktopNotification?
    var programTimer: DispatchWorkItem?
    var programExpiry: DispatchWorkItem?
    var programLastPosted: TimeInterval = -Double.infinity
    var programLastID = ""
    var programRevision = 0
    var programSubmission: Task<Void, Never>?
    var programPendingEpisode: Int?
    var programPendingWait: Int?
    var programPendingIsAttention = false
    var programActiveWait: Int?
    var programWaitGeneration = 0
    var programReportedEpisode: Int?
    /// Re-evaluate visibility after coalescing and asynchronous OS calls.
    var programCanDeliver: (DesktopNotification) -> Bool = { _ in true }
    var programBlocked = false
    var programBlockedNoticeDelivered = false
    /// Testable delivery boundary; production uses Notification Center.
    var programDelivery: ((DesktopNotification) -> Void)?
    /// Tests suspend/fail the same asynchronous boundaries without posting
    /// native notifications or requesting machine permissions.
    var programAuthorize: (() async -> Void)?
    var programSubmit: ((UNNotificationRequest) async throws -> Void)?
    var programRemove: (() -> Void)?
    var programNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// Whether macOS will deliver anything, so the settings page can explain
    /// an "on" switch that does nothing. Read from
    /// `UNUserNotificationCenter`, never stored: System Settings can change it
    /// at any time (D10).
    enum Permission: Equatable {
        /// Not asked yet; the prompt comes with the first long task.
        case notDetermined
        case granted
        /// Refused, or turned off in System Settings.
        case denied
    }

    /// Posted when a read finds permission denied.
    static let permissionDidChange = Notification.Name(
        "dev.noahqin.Corta.notificationPermissionDidChange")

    private(set) static var permission: Permission?

    /// Reads the state asynchronously and posts `permissionDidChange`.
    static func refreshPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let state: Permission =
                switch settings.authorizationStatus {
                case .notDetermined: .notDetermined
                case .denied: .denied
                default: .granted
                }
            Task { @MainActor in
                guard permission != state else { return }
                permission = state
                NotificationCenter.default.post(name: permissionDidChange, object: nil)
            }
        }
    }

    /// Opens System Settings: after a denial there is no re-prompt API.
    static func openSystemNotificationSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.notifications")
        else { return }
        NSWorkspace.shared.open(url)
    }

    init() {}

    /// OSC 133 C / D; the first call disables the heuristic.
    ///
    /// - Parameter running: true at OSC 133 C, false at D.
    /// - Parameter exitStatus: the finished command's status; nil on a start.
    /// - Parameter commandID: the finished command, for the click; nil on a
    ///   start.
    /// - Parameter window: the pane's window: nothing is posted while it is
    ///   key and shows this pane's tab.
    func noteCommandRunning(
        _ running: Bool, exitStatus: Int?, commandID: Int?, in window: NSWindow?
    ) {
        if !usesShellIntegration {
            usesShellIntegration = true
            clearTask()
        }
        defer { wasCommandRunning = running }
        guard taskThreshold() != nil else {
            if startedAt != nil { clearTask() }
            return
        }
        self.window = window
        if running, !wasCommandRunning {
            startTask()
        } else if !running, wasCommandRunning {
            finish(exitStatus: exitStatus, commandID: commandID)
        }
    }

    /// Whether the shell last reported a command running.
    var isCommandRunningNoted: Bool { wasCommandRunning }

    /// Return pressed: a task starts, unless the shell reports boundaries.
    func noteCommandSubmitted(in window: NSWindow?) {
        guard !usesShellIntegration else { return }
        guard taskThreshold() != nil else { return }
        self.window = window
        startTask()
        startedUptime = DispatchTime.now().uptimeNanoseconds
        scheduleIdleTimer(after: Self.idleGrace)
    }

    private func startTask() {
        clearTask()
        startedAt = Date()
        if taskDelivery == nil { requestAuthorizationOnce() }
        // Return and OSC 133 C can both precede the shell handing off the
        // terminal. Sample once after handoff, before even a one-second
        // threshold. At the next prompt the job is already gone.
        nameTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let name = self.foregroundProcessName(), ProgramText.validID(name) else { return }
                self.taskName = name
            }
        }
    }

    /// A closing pane or a replacement shell ends this session's tracking.
    func cancel() {
        cancelProgramNotifications()
        clearTask()
        usesShellIntegration = false
        wasCommandRunning = false
    }

    private func clearTask() {
        nameTimer?.invalidate()
        nameTimer = nil
        taskName = nil
        idleTimer?.invalidate()
        idleTimer = nil
        startedAt = nil
    }

    private func scheduleIdleTimer(after interval: TimeInterval) {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(
            withTimeInterval: interval, repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.idleTimerFired() }
        }
    }

    /// Finishes after `idleGrace` of quiet; output since then re-arms the
    /// timer for the rest of the grace, counted from that output.
    private func idleTimerFired() {
        guard !usesShellIntegration, startedAt != nil else { return }
        let remaining = Self.remainingGrace(
            now: DispatchTime.now().uptimeNanoseconds,
            lastActivity: max(startedUptime, lastOutputUptimeNanoseconds()))
        if let remaining {
            scheduleIdleTimer(after: remaining)
        } else {
            finish(exitStatus: nil, commandID: nil, grace: Self.idleGrace)
        }
    }

    /// The quiet time still owed before the task counts as finished, or nil
    /// once `idleGrace` has passed since `lastActivity`. Both on the
    /// `DispatchTime` uptime clock.
    nonisolated static func remainingGrace(now: UInt64, lastActivity: UInt64) -> TimeInterval? {
        let quiet = now > lastActivity ? Double(now - lastActivity) / 1e9 : 0
        return quiet >= idleGrace ? nil : idleGrace - quiet
    }

    private func finish(exitStatus: Int?, commandID: Int?, grace: TimeInterval = 0) {
        guard let startedAt else { return }
        defer { clearTask() }
        guard let threshold = taskThreshold() else { return }
        // The heuristic's grace is idle time, not work.
        let elapsed = Date().timeIntervalSince(startedAt) - grace
        guard elapsed >= threshold, !isWatched else { return }
        post(elapsed: elapsed, exitStatus: exitStatus, commandID: commandID)
    }

    /// The window is key and this pane's tab is the one it shows. Tabs share
    /// a window (D30): a finish in the tab behind is news.
    private var isWatched: Bool { Self.isWatched(windowIsKey: window?.isKeyWindow == true, tabInFront: tabInFront()) }

    nonisolated static func isWatched(windowIsKey: Bool, tabInFront: Bool) -> Bool { windowIsKey && tabInFront }

    private func post(elapsed: TimeInterval, exitStatus: Int?, commandID: Int?) {
        let content = UNMutableNotificationContent()
        content.title = title()
        let outcome: String
        if let exitStatus {
            if exitStatus == 0 {
                outcome = L10n.text("notification.finished")
            } else if exitStatus == 130 {
                outcome = L10n.text("commandHistory.statusInterrupted")
            } else {
                outcome = L10n.format("notification.failed", exitStatus)
            }
        } else if commandID != nil {
            // OSC 133 finished the command without a usable status.
            outcome = L10n.text("failure.unknownExit")
        } else {
            outcome = L10n.text("notification.finished")
        }
        let summary = L10n.format("notification.body", outcome, Self.duration(elapsed))
        content.body = taskName.map { "\($0) — \(summary)" } ?? summary
        content.sound = nil
        // A window number and command id: enough to find it, no text.
        var userInfo: [String: Any] = [:]
        if let windowNumber = window?.windowNumber { userInfo["windowNumber"] = windowNumber }
        userInfo["paneID"] = paneID.uuidString
        userInfo["sessionGeneration"] = sessionGeneration
        if let commandID { userInfo["commandID"] = commandID }
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        if let taskDelivery {
            taskDelivery(request)
        } else {
            UNUserNotificationCenter.current().add(request)
        }
    }

    /// "2m 15s", "45s".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return L10n.format("duration.seconds", total) }
        let minutes = total / 60
        let remainder = total % 60
        if minutes < 60 {
            return remainder == 0
                ? L10n.format("duration.minutes", minutes) : L10n.format("duration.minutesSeconds", minutes, remainder)
        }
        let hours = minutes / 60
        return L10n.format("duration.hoursMinutes", hours, minutes % 60)
    }

    /// Asked at the first task, not at launch.
    private func requestAuthorizationOnce() {
        guard !Self.didRequestAuthorization else { return }
        Self.didRequestAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            // Keep the result, so the setting never claims "on" falsely.
            Task { @MainActor in
                let state: Permission = granted ? .granted : .denied
                guard Self.permission != state else { return }
                Self.permission = state
                NotificationCenter.default.post(name: Self.permissionDidChange, object: nil)
            }
        }
    }
}
