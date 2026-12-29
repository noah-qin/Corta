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
import UserNotifications

/// Quitting: the question when something runs, and the last writes.
extension AppDelegate {
    /// Confirms ⌘Q with something running; quitting bypasses
    /// `windowShouldClose`. A sheet on the key terminal window (or the first
    /// visible one), answered later; app-modal, answered now, when none is
    /// visible.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // On the way out AppKit resolves what this app still promises on any
        // pasteboard, and a dragged SFTP row's file is a promise nobody can keep
        // by then: that wait never ended, and the app never quit. Dropping the
        // promise costs nothing if the quit is cancelled: its drag is over.
        AppPasteboard.drag.clearContents()
        guard !isAskingToTerminate, !isTerminating else { return .terminateCancel }
        let running = windowControllers.flatMap { $0.window?.terminalSplits ?? [] }
            .flatMap(\.panes).filter(\.hasSessionRequiringCloseConfirmation)
        guard let split = windowControllers.first?.window?.terminalSplit,
            split.needsCloseConfirmation(for: running)
        else {
            return beginTerminationSave()
        }
        // A window is already asking whether to close what runs in it: a
        // second, app-wide question on top would ask the same thing twice.
        // Its sheet comes forward and answers first.
        if let asking = Self.windowAskingToClose(among: windowControllers.compactMap(\.window)) {
            NSApp.activate()
            asking.makeKeyAndOrderFront(nil)
            asking.attachedSheet?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        // Only terminal windows with room to present a confirmation sheet.
        let windows = windowControllers.compactMap { controller -> NSWindow? in
            guard let terminal = controller as? TerminalWindowController
            else { return nil }
            return terminal.window
        }.filter { NSAlert.canPresentSheet(on: $0) }
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
            let presenter = window.terminalSplit
        else {
            let alert = split.closeAlert(for: running, scope: L10n.text("close.scope.app"))
            if alert.runModal() == .alertFirstButtonReturn {
                return beginTerminationSave()
            }
            return .terminateCancel
        }
        isAskingToTerminate = true
        if let terminal = window.windowController as? TerminalWindowController {
            terminal.isConfirmingWorkspaceClose = true
        }
        presenter.confirmClose(of: running, scope: L10n.text("close.scope.app"), in: window) { [weak self] confirmed in
            self?.isAskingToTerminate = false
            if let terminal = window.windowController as? TerminalWindowController {
                terminal.isConfirmingWorkspaceClose = false
            }
            if confirmed, self?.beginTerminationSave() == .terminateLater { return }
            NSApp.reply(toApplicationShouldTerminate: confirmed)
        }
        return .terminateLater
    }

    private func finishRecordingsBeforeQuit() -> NSApplication.TerminateReply {
        guard SimulatorRecordings.shared.hasPending else { return .terminateNow }
        Task {
            await SimulatorRecordings.shared.prepareToQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        AppPasteboard.releaseFixtures()
        stallTimer?.invalidate()
        stallTimer = nil
        droppedFilesExpiryTimer?.invalidate()
        droppedFilesExpiryTimer = nil
        isTerminating = true
        let (writes, deadline) = beginLastWrites()
        ZshBootstrap.removeGeneratedFiles()
        // The askpass socket and its directory.
        SSHAskpassBroker.shared.stop()
        // The opt-in simulator CLI socket, its directory, and temp screenshots.
        CortaSocketServer.shared.stop()
        // The secure-input count must reach zero before exit.
        SecureInput.shared.disengage()
        // Not every quit path reaches `windowWillClose`; tear down explicitly
        // rather than leave children to SIGHUP.
        for controller in windowControllers {
            (controller as? TerminalWindowController)?.container.simulatorSidebar?.stop()
            for split in controller.window?.terminalSplits ?? [] { split.teardown() }
        }
        // Shut down simulators that Corta itself booted without interrupting
        // externally managed Xcode/DeviceHub instances.
        SimulatorDeviceRegistry.shared.cancelLaunchesOnQuit()
        for (udid, boot) in SimulatorLifecycleTracker.shared.drainBoots() {
            guard !SimulatorRecordings.shared.isBusy(udid) else { continue }
            if !AndroidEmulatorManager.isAndroidUDID(udid) {
                SimulatorHIDBridge.shared.invalidate(udid: udid)
            }
            writes.enter()
            Task.detached(priority: .userInitiated) {
                defer { writes.leave() }
                guard await boot.matches() else { return }
                if AndroidEmulatorManager.isAndroidUDID(udid) {
                    guard let launch = boot.android else { return }
                    AndroidEmulatorManager.shutdownBlocking(udid: udid, expecting: launch, timeoutSeconds: 2.5)
                } else {
                    SimctlManager.shutdownBlocking(udid: udid, timeoutSeconds: 2.5)
                }
            }
        }
        // Not left to the panes' background removals: the process is ending.
        // The wait starts now, after the teardown, so the time it took does
        // not come out of what the writes are given.
        let waitDeadline = max(deadline, DispatchTime.now() + Self.quitFlushDeadline)
        FileDropStorage.removeThisRun(into: writes, deadline: waitDeadline)
        if writes.wait(timeout: waitDeadline) == .success { AppPaths.removeTestStage() }
    }

    /// Resolve workspace and settings writes while AppKit can still cancel quit and service
    /// a review's main-thread check. Only then start irreversible cleanup.
    func beginTerminationSave(
        timeout: DispatchTimeInterval = AppDelegate.quitFlushDeadline,
        configuration: ConfigurationStore = .shared,
        confirmFailure: @escaping @MainActor (WorkspaceQuitSave.Outcome) -> Bool = AppDelegate.confirmUnsavedQuit,
        confirmSettingsFailure: @escaping @MainActor (String) -> Bool = AppDelegate.confirmUnsavedSettingsQuit,
        reply: @escaping @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    ) -> NSApplication.TerminateReply {
        let deadline = DispatchTime.now() + timeout
        workspaces.suspendAutoSave()
        let batch = workspaces.flushAllAutoSaves()
        guard batch.requested > 0 || configuration.hasPendingEdits else { return commitTermination() }
        isAskingToTerminate = true
        Task {
            let outcome = await batch.result(until: deadline)
            var confirmed = outcome == .saved || confirmFailure(outcome)
            if confirmed, let reason = await configuration.unsavedSettingsReason(until: deadline) {
                confirmed = confirmSettingsFailure(reason)
            }
            isAskingToTerminate = false
            guard confirmed else {
                for id in batch.ownerIDs { workspaces.deferredAutoSaves.insert(id) }
                workspaces.resumeAutoSave()
                reply(false)
                return
            }
            if commitTermination() == .terminateNow { reply(true) }
        }
        return .terminateLater
    }

    private static func confirmUnsavedSettingsQuit(_ reason: String) -> Bool {
        confirmQuit(title: L10n.text("settings.config.title"), detail: reason)
    }

    private static func confirmUnsavedQuit(_ outcome: WorkspaceQuitSave.Outcome) -> Bool {
        let reason = (NSApp?.delegate as? AppDelegate)?.workspaces.snapshot.isWritable == false
            ? L10n.text("workspace.readOnly")
            : L10n.text("workspace.writeFailed")
        let detail = outcome == .timedOut ? POSIXError(.ETIMEDOUT).localizedDescription : reason
        return confirmQuit(title: L10n.text("workspace.savedLayouts"), detail: detail)
    }

    private static func confirmQuit(title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.addButton(withTitle: L10n.text("menu.quitCorta"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Preserve the live arrangement before AppKit clears window bindings.
    private func commitTermination() -> NSApplication.TerminateReply {
        pendingLayoutSave?.cancel()
        pendingLayoutSave = nil
        isTerminating = true
        didQueueTerminationSave = true
        saveWindowStates()
        return finishRecordingsBeforeQuit()
    }
}
