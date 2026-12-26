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
    func selectDevice(_ chosen: CortaIPCDevice) {
        onTargetChange?()
        bootTask?.cancel()
        bootTask = nil
        if model.device?.udid.simulatorKey != chosen.udid.simulatorKey {
            beginDeviceSwitchTransition(toBooted: chosen.state == "Booted")
            stopPolling()
            stopLiveStream(resetOrientation: false)
            stopActiveRecordingIfNeeded()
            setKeyboardCapture(false)
            model.isShowingInspector = false
            model.isShowingApps = false
            model.isSlowAnimationsEnabled = false
            model.activeLocationID = "none"
            model.previewImage = nil
        }
        model.selectedDeviceUDID = chosen.udid
        model.device = chosen
        model.bundleId = nil
        model.lastError = nil
        model.hidError = nil
        updateChromeProfile(for: chosen)
        if chosen.state == "Booted" {
            model.isBooting = false
            if !AndroidEmulatorManager.isAndroidUDID(chosen.udid) {
                SimulatorHIDBridge.shared.warmUp(udid: chosen.udid)
            }
            startLiveStream(for: chosen.udid)
        } else {
            stopLiveStream(animateSidebar: true)
            stopPolling()
            model.previewImage = nil
            model.isBooting = false
        }
    }

    func bootSelectedDevice() {
        onTargetChange?()
        guard let target = model.selectedDevice else { return }
        let wasAlreadyBooted = target.state == "Booted"
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        bootTask?.cancel()
        stopLiveStream(animateSidebar: true)
        stopPolling()
        model.device = target
        model.selectedDeviceUDID = target.udid
        model.isBooting = true
        model.previewImage = nil
        model.lastError = nil
        model.hidError = nil
        updateChromeProfile(for: target)

        bootTask = Task { [weak self] in
            do {
                if isAndroid {
                    _ = try await AndroidEmulatorManager.bootIfNeeded(udid: target.udid)
                } else {
                    try await SimctlManager.bootIfNeeded(udid: target.udid)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    var booted = target
                    booted.state = "Booted"
                    self.model.device = booted
                    self.model.isBooting = false
                    if !wasAlreadyBooted {
                        SimulatorLifecycleTracker.shared.markBootedByCorta(udid: booted.udid)
                    }
                    if !isAndroid {
                        SimulatorHIDBridge.shared.warmUp(udid: booted.udid)
                    }
                    self.startLiveStream(for: booted.udid)
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.model.isBooting = false
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func shutdownActiveDevice() {
        onTargetChange?()
        guard let active = model.device else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(active.udid)
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingTextInput = false
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        stopLiveStream(animateSidebar: true)
        stopPolling()
        clearTransitionOverlay()
        knownOrientations.removeValue(forKey: active.udid.simulatorKey)
        if !isAndroid {
            SimulatorHIDBridge.shared.invalidate(udid: active.udid)
        }
        model.previewImage = nil
        model.lastError = nil
        model.hidError = nil
        model.isSlowAnimationsEnabled = false
        model.activeLocationID = "none"
        Task { [weak self] in
            do {
                try await SimulatorRecordings.shared.finalizeBeforeShutdown(active.udid)
                if isAndroid {
                    try await AndroidEmulatorManager.shutdown(udid: active.udid)
                } else {
                    try await SimctlManager.shutdown(udid: active.udid)
                }
                await MainActor.run {
                    SimulatorLifecycleTracker.shared.markShutdown(udid: active.udid)
                    guard let self, self.isPanelOpen, self.model.device?.udid == active.udid else { return }
                    var shut = active
                    shut.state = "Shutdown"
                    self.model.device = shut
                    self.model.bundleId = nil
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                await MainActor.run {
                    self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func presentCreateDeviceSheet() {
        var sheetController: NSHostingController<SimulatorCreateSheet>?
        let sheetView = SimulatorCreateSheet(
            onCreated: { [weak self] newUDID in
                if let controller = sheetController {
                    self?.dismiss(controller)
                }
                self?.refreshDevices(autoAttachBooted: false, preferredUDID: newUDID)
                self?.showToast(L10n.text("simulator.sidebar.deviceCreated"))
            },
            onCancel: { [weak self] in
                if let controller = sheetController {
                    self?.dismiss(controller)
                }
            })
        let controller = NSHostingController(rootView: sheetView)
        sheetController = controller
        presentAsSheet(controller)
    }
}
