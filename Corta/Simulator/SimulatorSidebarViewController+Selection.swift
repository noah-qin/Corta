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
        let registry = SimulatorDeviceRegistry.shared
        let starting = registry.isStarting(chosen.udid)
        var chosen = chosen
        if starting { chosen.state = "Booting" }
        if model.device?.udid.simulatorKey != chosen.udid.simulatorKey {
            beginDeviceSwitchTransition(toBooted: chosen.state == "Booted")
            stopPolling()
            // A visible pose awaiting its acknowledgement belongs to the
            // outgoing device, even while the next live screen connects.
            stopLiveStream(resetOrientation: isRotatingLocally)
            stopActiveRecordingIfNeeded()
            setKeyboardCapture(false)
            model.invalidateInspector()
            model.isShowingApps = false
            model.previewImage = nil
        }
        model.selectedDeviceUDID = chosen.udid
        model.device = chosen
        model.bundleId = nil
        model.isBooting = starting
        model.lastError = chosen.state == "Booted" ? nil : registry.launchErrors[chosen.udid.simulatorKey]
        model.hidError = nil
        updateChromeProfile(for: chosen)
        if chosen.state == "Booted" {
            connectBootedDevice(chosen.udid)
        } else {
            stopLiveStream(animateSidebar: true)
            stopPolling()
            model.previewImage = nil
        }
    }

    func bootSelectedDevice() {
        guard let target = model.selectedDevice, !model.isBooting else { return }
        onTargetChange?()
        SimulatorDeviceRegistry.shared.launch(target) {
            if AndroidEmulatorManager.isAndroidUDID(target.udid) {
                try await AndroidEmulatorManager.bootIfNeeded(udid: target.udid)
            } else {
                try await SimctlManager.bootIfNeeded(udid: target.udid)
            }
        }
    }

    func launchChanged(_ device: CortaIPCDevice, error: String?) {
        let key = device.udid.simulatorKey
        if let index = model.availableDevices.firstIndex(where: { $0.udid.simulatorKey == key }) {
            model.availableDevices[index] = device
        } else {
            model.availableDevices.append(device)
        }
        let starting = device.state == "Booting"
        if model.device?.udid.simulatorKey == key {
            model.isBooting = starting
            model.device = device
            model.lastError = error
            if starting {
                stopActiveRecordingIfNeeded()
                setKeyboardCapture(false)
                stopLiveStream(animateSidebar: true)
                stopPolling()
                clearTransitionOverlay()
                model.previewImage = nil
                model.hidError = nil
            } else if error == nil {
                connectBootedDevice(device.udid)
            }
        }
        if !starting { refreshDevices(autoAttachBooted: false) }
    }

    func shutdownActiveDevice() {
        onTargetChange?()
        guard let active = model.device, let target = model.actionTarget else { return }
        let tracker = SimulatorLifecycleTracker.shared
        let bootID = tracker.trackedBootID(active.udid)
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(active.udid)
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingTextInput = false
        model.isShowingDevicePicker = false
        model.invalidateInspector()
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
        Task { [weak self] in
            do {
                try await SimulatorRecordings.shared.finalizeBeforeShutdown(active.udid)
                guard tracker.trackedBootID(active.udid) == bootID else { return }
                if isAndroid {
                    try await AndroidEmulatorManager.shutdown(udid: active.udid)
                } else {
                    try await SimctlManager.shutdown(udid: active.udid)
                }
                await MainActor.run {
                    guard tracker.markShutdown(udid: active.udid, ifCurrent: bootID) else { return }
                    guard let self, target.acceptsShutdownResult(
                        current: self.model.actionTarget, panelOpen: self.isPanelOpen) else { return }
                    var shut = active
                    shut.state = "Shutdown"
                    self.model.device = shut
                    self.model.bundleId = nil
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                await MainActor.run {
                    guard tracker.trackedBootID(active.udid) == bootID else { return }
                    guard let self, target.acceptsShutdownResult(
                        current: self.model.actionTarget, panelOpen: self.isPanelOpen) else { return }
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func presentCreateDeviceSheet() {
        presentAsSheet(makeCreateDeviceSheet())
    }

    func makeCreateDeviceSheet() -> NSHostingController<SimulatorCreateSheet> {
        // The hosting controller owns the root view and both callbacks.
        weak var sheetController: NSHostingController<SimulatorCreateSheet>?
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
        return controller
    }
}

nonisolated extension SimulatorActionTarget {
    func acceptsShutdownResult(current: Self?, panelOpen: Bool) -> Bool {
        guard panelOpen, let current, current.session == session, current.epoch == epoch,
            current.udid == udid, current.platform == platform else { return false }
        // Android clears the cached port before the final shutdown check.
        // A different live port belongs to a replacement, even with the same name.
        return current.androidSerial == nil || current.androidSerial == androidSerial
    }
}
