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
    func refreshDevices(autoAttachBooted: Bool, preferredUDID: String? = nil) {
        guard isPanelOpen else { return }
        if model.isLoadingDevices {
            pendingRefresh = true
            return
        }
        model.isLoadingDevices = true
        pendingRefresh = false
        let previousDevices = model.availableDevices
        refreshTask = Task { [weak self] in
            async let iosResult: Result<[CortaIPCDevice], Error> = {
                do {
                    return .success(try await SimctlManager.listDevices())
                } catch {
                    return .failure(error)
                }
            }()
            async let androidList = AndroidEmulatorManager.listDevices()

            let (iosRes, androidDevices) = await (iosResult, androidList)
            let iosDevices: [CortaIPCDevice]
            let iosError: Error?
            switch iosRes {
            case .success(let list):
                iosDevices = list
                iosError = nil
            case .failure(let error):
                // Keep the last good iOS list so a transient simctl timeout
                // does not blank a live panel.
                iosDevices = previousDevices.filter { $0.platform != "android" }
                iosError = error
            }
            let devices = (iosDevices + androidDevices).sorted(by: Self.deviceOrder)

            await MainActor.run {
                guard let self, self.isPanelOpen, !Task.isCancelled else { return }
                self.model.isLoadingDevices = false
                if let iosError {
                    if devices.isEmpty {
                        self.model.lastError = (iosError as? CortaIPCError)?.message ?? iosError.localizedDescription
                    }
                } else {
                    self.model.lastError = nil
                    if self.model.hidError?.localizedCaseInsensitiveContains("timed out") == true {
                        self.model.hidError = nil
                    }
                }
                self.model.availableDevices = devices

                self.applyDevices(devices, preferredUDID: preferredUDID, autoAttachBooted: autoAttachBooted)
                self.drainPendingRefreshIfNeeded()
            }
        }
    }

    nonisolated private static func deviceOrder(_ lhs: CortaIPCDevice, _ rhs: CortaIPCDevice) -> Bool {
        let lhsBooted = lhs.state == "Booted"
        let rhsBooted = rhs.state == "Booted"
        if lhsBooted != rhsBooted { return lhsBooted }
        if lhs.platform != rhs.platform { return lhs.platform == "ios" }
        return false
    }

    private func applyDevices(_ devices: [CortaIPCDevice], preferredUDID: String?, autoAttachBooted: Bool) {
        if let preferredUDID,
            let preferred = devices.first(where: { $0.udid.simulatorKey == preferredUDID.simulatorKey })
        {
            selectDevice(preferred)
            return
        }
        if let current = model.device {
            if let refreshed = devices.first(where: { $0.udid == current.udid }) {
                reconcile(refreshed)
            } else {
                handleExternalShutdown(udid: current.udid)
                chooseReplacement(devices, attach: true)
            }
        } else if autoAttachBooted, let booted = devices.first(where: { $0.state == "Booted" }) {
            model.isBooting = false
            chooseReplacement([booted], attach: true)
        } else if model.selectedDeviceUDID == nil {
            chooseReplacement(devices, attach: false)
        }
    }

    private func chooseReplacement(_ devices: [CortaIPCDevice], attach: Bool) {
        let next = devices.first(where: { $0.state == "Booted" })
            ?? devices.first(where: { $0.name.hasPrefix("iPhone") })
            ?? devices.first
        model.device = next
        model.selectedDeviceUDID = next?.udid
        updateChromeProfile(for: next)
        if attach, let next, next.state == "Booted" { connectBootedDevice(next.udid) }
    }

    private func connectBootedDevice(_ udid: String) {
        if !AndroidEmulatorManager.isAndroidUDID(udid) {
            SimulatorHIDBridge.shared.warmUp(udid: udid)
        }
        startLiveStream(for: udid)
    }

    private func reconcile(_ device: CortaIPCDevice) {
        model.device = device
        updateChromeProfile(for: device)
        guard !model.isBooting else { return }
        let id = device.udid
        guard device.state == "Booted" else {
            handleExternalShutdown(udid: id)
            return
        }
        let matches = AndroidEmulatorManager.isAndroidUDID(id)
            ? androidScreenStream?.udid == id || pendingAndroidStreamUDID == id
            : screenStream?.udid == id.simulatorKey || pendingIOSStreamUDID == id.simulatorKey
        if !matches { connectBootedDevice(id) }
    }

    private func drainPendingRefreshIfNeeded() {
        guard pendingRefresh else { return }
        pendingRefresh = false
        refreshDevices(autoAttachBooted: false)
    }

    private func handleExternalShutdown(udid: String) {
        let hadActiveState = screenStream != nil
            || androidScreenStream != nil
            || refreshTimer != nil
            || model.isRecording || recordingTask != nil
            || model.hasLiveStream
            || model.previewImage != nil
            || model.bundleId != nil
        guard hadActiveState else { return }
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingTextInput = false
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        stopLiveStream(animateSidebar: true)
        stopPolling()
        clearTransitionOverlay()
        knownOrientations.removeValue(forKey: udid.simulatorKey)
        if !AndroidEmulatorManager.isAndroidUDID(udid) {
            SimulatorHIDBridge.shared.invalidate(udid: udid)
        }
        SimulatorLifecycleTracker.shared.markShutdown(udid: udid)
        model.previewImage = nil
        model.bundleId = nil
        model.hidError = nil
        model.isSlowAnimationsEnabled = false
        model.activeLocationID = "none"
    }
}
