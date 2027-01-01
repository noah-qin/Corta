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
        manage(active, epoch: model.selectionEpoch, restarting: true) { sidebar in
            sidebar.model.isShowingTextInput = false
            sidebar.model.isShowingDevicePicker = false
            sidebar.model.invalidateInspector()
            sidebar.model.isShowingApps = false
            await SimulatorDeviceRegistry.shared.launch(active) {
                if AndroidEmulatorManager.isAndroidUDID(active.udid) {
                    try await AndroidEmulatorManager.restart(udid: active.udid)
                } else {
                    try await SimctlManager.restart(udid: active.udid)
                }
            }.value
        }
    }

    func confirmAndEraseSelectedDevice() {
        guard let target = model.selectedDevice, !model.isBooting else { return }
        let epoch = model.selectionEpoch
        let directory = AndroidEmulatorManager.metadata(for: target.udid)?.avdDirectoryURL
        confirmErase(of: target) { [weak self] target in
            self?.manage(target, epoch: epoch, directory: directory) { sidebar in
                sidebar.prepareToErase(target.udid)
                let message: String
                if AndroidEmulatorManager.isAndroidUDID(target.udid) {
                    let result = try await AndroidEmulatorManager.erase(udid: target.udid)
                    message = await Self.androidEraseMessage { result }
                } else {
                    try await SimctlManager.erase(udid: target.udid)
                    message = L10n.text("simulator.sidebar.deviceErased")
                }
                sidebar.didRemove(target, message: message)
            }
        }
    }

    // A cached row is useful for display, never for confirming a mutation.
    // Re-read only the target platform after the sheet and any export.
    static func verifyManagementTarget(_ target: CortaIPCDevice, rows: [CortaIPCDevice]) throws {
        let matches = rows.filter { $0.udid.simulatorKey == target.udid.simulatorKey }
        guard matches == [target], ["Booted", "Shutdown"].contains(target.state) else {
            throw CortaIPCError(code: "DEVICE_CHANGED", message: "Simulator device changed. Refresh and try again.")
        }
    }

    private static func managementInventory(
        for id: String, restarting: Bool, directory: URL?
    ) async throws -> [CortaIPCDevice] {
        guard AndroidEmulatorManager.isAndroidUDID(id) else { return try await SimctlManager.listDevices() }
        let rows = try await AndroidEmulatorManager.deviceInventory()?.get() ?? []
        if !restarting {
            guard let directory, AndroidEmulatorManager.metadata(for: id)?.avdDirectoryURL == directory
            else { throw AndroidEmulatorManager.DiskTarget.changed }
        }
        return rows
    }

    private func manage(
        _ target: CortaIPCDevice, epoch: UInt64, restarting: Bool = false, directory: URL? = nil,
        perform: @escaping @MainActor (SimulatorSidebarViewController) async throws -> Void
    ) {
        let registry = SimulatorDeviceRegistry.shared
        let current: @MainActor @Sendable () -> Bool = { [self] in
            isPanelOpen && model.selectionEpoch == epoch && model.selectedDevice == target
                && !model.isBooting && !registry.isStarting(target.udid)
                && registry.inventoryStatus.isSelectable(target)
        }
        guard current() else { return }
        Task {
            do {
                let checkedChange: @MainActor @Sendable () async throws -> Void = { [self] in
                    guard current() else { return }
                    let rows = try await Self.managementInventory(
                        for: target.udid, restarting: restarting, directory: directory)
                    try Task.checkCancellation()
                    guard current() else { return }
                    try Self.verifyManagementTarget(target, rows: rows)
                    knownOrientations.removeValue(forKey: target.udid.simulatorKey)
                    if !AndroidEmulatorManager.isAndroidUDID(target.udid) {
                        SimulatorHIDBridge.shared.invalidate(udid: target.udid)
                    }
                    try await perform(self)
                }
                try await SimulatorRecordings.shared.withDeviceChange(target.udid) {
                    if restarting {
                        // Restart acquires the boot queue itself.
                        try await checkedChange()
                    } else {
                        try await SimulatorBootQueue.shared.perform { try await checkedChange() }
                    }
                }
            } catch {
                guard isPanelOpen, model.selectionEpoch == epoch else { return }
                if (error as? CortaIPCError)?.code == "RECORD_EXPORT_FAILED" {
                    model.showIssue(SimulatorIssue(error, context: .record))
                } else {
                    model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
                refreshDevices(autoAttachBooted: false)
            }
        }
    }

    private func didRemove(_ target: CortaIPCDevice, message: String) {
        SimulatorLifecycleTracker.shared.markShutdown(udid: target.udid)
        if model.selectedDevice?.udid == target.udid { showToast(message) }
        refreshDevices(autoAttachBooted: false)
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
            setKeyboardCapture(false)
            model.invalidateInspector()
            model.isShowingApps = false
            stopLiveStream(animateSidebar: true)
            stopPolling()
            model.previewImage = nil
            model.bundleId = nil
        }
    }

    func showSelectedDeviceInFinder() {
        guard let target = model.selectedDevice else { return }
        let url: URL
        if AndroidEmulatorManager.isAndroidUDID(target.udid) {
            guard let avdDir = AndroidEmulatorManager.avdDirectoryURL(for: target.udid) else {
                model.showIssue(SimulatorIssue(missingFolderFor: target.name))
                return
            }
            url = avdDir
        } else {
            url = SimulatorHIDBridge.shared.deviceDataDirectoryURL(for: target.udid)
        }
        revealDeviceFolder(url, for: target.name) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    func revealDeviceFolder(_ url: URL, for device: String, reveal: (URL) -> Void) {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
            model.showIssue(SimulatorIssue(missingFolderFor: device, path: url.path))
            return
        }
        if model.actionIssue?.context == .deviceFolder { model.hidError = nil }
        reveal(url)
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

        let epoch = model.selectionEpoch
        let directory = AndroidEmulatorManager.metadata(for: target.udid)?.avdDirectoryURL
        confirm(alert) { [weak self] in
            self?.manage(target, epoch: epoch, directory: directory) { sidebar in
                sidebar.prepareToErase(target.udid)
                if AndroidEmulatorManager.isAndroidUDID(target.udid) {
                    try await AndroidEmulatorManager.deleteAVD(udid: target.udid)
                } else {
                    try await SimctlManager.deleteDevice(udid: target.udid)
                }
                sidebar.didRemove(target, message: L10n.text("simulator.sidebar.deviceDeleted"))
            }
        }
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
