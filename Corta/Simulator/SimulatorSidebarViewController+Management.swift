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
import IOSurface
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension SimulatorSidebarViewController {
    func restartActiveDevice() {
        onTargetChange?()
        guard let active = model.device, model.isActiveBooted else { return }
        model.isShowingTextInput = false
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(active.udid)
        knownOrientations.removeValue(forKey: active.udid.simulatorKey)
        if !isAndroid { SimulatorHIDBridge.shared.invalidate(udid: active.udid) }
        model.isSlowAnimationsEnabled = false
        SimulatorDeviceRegistry.shared.launch(active) {
            if isAndroid {
                try await AndroidEmulatorManager.restart(udid: active.udid)
            } else {
                try await SimctlManager.restart(udid: active.udid)
            }
        }
    }

    func confirmAndEraseSelectedDevice() {
        guard let target = model.selectedDevice, !model.isBooting else { return }
        confirmErase(of: target) { [weak self] target in
            let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
            guard let self, !SimulatorDeviceRegistry.shared.isStarting(target.udid) else { return }
            self.prepareToErase(target.udid)
            knownOrientations.removeValue(forKey: target.udid.simulatorKey)
            if !isAndroid {
                SimulatorHIDBridge.shared.invalidate(udid: target.udid)
            }
            SimulatorLifecycleTracker.shared.markShutdown(udid: target.udid)
            Task { [weak self] in
                do {
                    let message: String
                    if isAndroid {
                        message = await Self.androidEraseMessage {
                            try await AndroidEmulatorManager.erase(udid: target.udid)
                        }
                    } else {
                        try await SimctlManager.erase(udid: target.udid)
                        message = L10n.text("simulator.sidebar.deviceErased")
                    }
                    await MainActor.run {
                        guard let self else { return }
                        self.showToast(message)
                        self.refreshDevices(autoAttachBooted: false)
                    }
                } catch {
                    await MainActor.run {
                        self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    }
                }
            }
        }
    }

    func confirmErase(of target: CortaIPCDevice, perform: @escaping @MainActor (CortaIPCDevice) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
        alert.messageText = L10n.format(isAndroid
            ? "simulator.sidebar.eraseConfirmTitle.android" : "simulator.sidebar.eraseConfirmTitle", target.name)
        alert.informativeText = L10n.text(isAndroid
            ? "simulator.sidebar.eraseConfirmMessage.android" : "simulator.sidebar.eraseConfirmMessage")
        alert.addButton(withTitle: L10n.text("simulator.sidebar.eraseConfirmAction"))
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.requireExplicitChoice(cancel: cancel)
        if let eraseButton = alert.buttons.first {
            eraseButton.hasDestructiveAction = true
        }

        confirm(alert) { perform(target) }
    }

    static func androidEraseMessage(
        _ erase: @MainActor () async throws -> AndroidEmulatorManager.EraseResult
    ) async -> String {
        do {
            switch try await erase() {
            case .noMatches: return L10n.text("simulator.sidebar.deviceErased.android.empty")
            case .removed: return L10n.text("simulator.sidebar.deviceErased.android.removed")
            case .partial: return L10n.text("simulator.sidebar.deviceErased.android.partial")
            case .failed: return L10n.text("simulator.sidebar.deviceErased.android.failed")
            case .unreadable: return L10n.text("simulator.sidebar.deviceErased.android.unreadable")
            }
        } catch {
            if (error as? CortaIPCError)?.code == "DEVICE_NOT_FOUND" {
                return L10n.text("simulator.sidebar.deviceErased.android.unreadable")
            }
            return L10n.text("simulator.sidebar.deviceErased.android")
        }
    }

    private func prepareToErase(_ udid: String) {
        if model.device?.udid.simulatorKey == udid.simulatorKey {
            stopActiveRecordingIfNeeded()
            setKeyboardCapture(false)
            model.isShowingInspector = false
            model.isShowingApps = false
            stopLiveStream(animateSidebar: true)
            stopPolling()
            model.previewImage = nil
            model.bundleId = nil
            model.isSlowAnimationsEnabled = false
            model.activeLocationID = "none"
        }
    }

    func showSelectedDeviceInFinder() {
        guard let target = model.selectedDevice else { return }
        let url: URL
        if AndroidEmulatorManager.isAndroidUDID(target.udid) {
            guard let avdDir = AndroidEmulatorManager.avdDirectoryURL(for: target.udid) else { return }
            url = avdDir
        } else {
            url = SimulatorHIDBridge.shared.deviceDataDirectoryURL(for: target.udid)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            model.lastError = url.path
        }
    }

    func installAndLaunchDroppedApp(
        _ url: URL, target: SimulatorActionTarget, install: @MainActor (URL) async throws -> String
    ) async {
        guard model.actionTarget == target else { return }
        do {
            let bundleID = try await install(url)
            guard model.actionTarget == target else { return }
            model.bundleId = bundleID
            model.hidError = nil
            showToast(L10n.format("simulator.apps.installedToast", url.lastPathComponent))
            refreshPreviewSoon()
        } catch {
            guard model.actionTarget == target else { return }
            model.showIssue(SimulatorIssue(error, context: .apps))
        }
    }

    func confirmAndDeleteSelectedDevice() {
        guard let target = model.selectedDevice, !model.isBooting else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.format("simulator.sidebar.deleteConfirmTitle", target.name)
        alert.informativeText = L10n.text("simulator.sidebar.deleteConfirmMessage")
        alert.addButton(withTitle: L10n.text("simulator.sidebar.deleteConfirmAction"))
        let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
        alert.requireExplicitChoice(cancel: cancel)
        if let deleteButton = alert.buttons.first {
            deleteButton.hasDestructiveAction = true
        }

        let performDelete: @MainActor () -> Void = { [weak self] in
            guard let self, !SimulatorDeviceRegistry.shared.isStarting(target.udid) else { return }
            if self.model.device?.udid.simulatorKey == target.udid.simulatorKey {
                self.stopActiveRecordingIfNeeded()
                self.stopLiveStream(animateSidebar: true)
                self.stopPolling()
                self.model.previewImage = nil
                self.model.bundleId = nil
            }
            knownOrientations.removeValue(forKey: target.udid.simulatorKey)
            let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
            if !isAndroid {
                SimulatorHIDBridge.shared.invalidate(udid: target.udid)
            }
            SimulatorLifecycleTracker.shared.markShutdown(udid: target.udid)
            Task { [weak self] in
                do {
                    if isAndroid {
                        try await AndroidEmulatorManager.deleteAVD(udid: target.udid)
                    } else {
                        try await SimctlManager.deleteDevice(udid: target.udid)
                    }
                    await MainActor.run {
                        guard let self else { return }
                        self.showToast(L10n.text("simulator.sidebar.deviceDeleted"))
                        self.refreshDevices(autoAttachBooted: false)
                    }
                } catch {
                    await MainActor.run {
                        self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    }
                }
            }
        }

        confirm(alert, perform: performDelete)
    }

    private func confirm(_ alert: NSAlert, perform: @escaping @MainActor () -> Void) {
        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    MainActor.assumeIsolated { perform() }
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            perform()
        }
    }
}
