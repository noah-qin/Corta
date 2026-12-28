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
    func startObservingDeviceSet() {
        SimulatorDeviceRegistry.shared.attach(self)
    }

    func stopObservingDeviceSet() {
        SimulatorDeviceRegistry.shared.detach(self)
    }

    func scheduleExternalSyncRefresh() {
        externalSyncTask?.cancel()
        externalSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.refreshDevices(autoAttachBooted: false)
        }
    }

    func updateChromeProfile(for device: CortaIPCDevice?) {
        chromeTask?.cancel()
        chromeTask = nil
        // Selection can outlive the preview. Never load CoreSimulator for a
        // closed viewer. Both show paths resolve the current selection on open.
        guard isPanelOpen else { return }
        guard let device else {
            model.chromeProfile = .defaultPhone
            onTabletChange?(false)
            return
        }
        let udid = device.udid
        let typeID = SimctlManager.deviceTypeIdentifier(for: udid)
        if let cached = SimulatorDeviceChrome.cachedProfile(
            udid: udid, deviceTypeIdentifier: typeID)
        {
            onTabletChange?(cached.isTablet)
            if model.chromeProfile != cached {
                model.chromeProfile = cached
                if !model.isAndroid { synchronizePipeline() }
            }
            return
        }
        if !AndroidEmulatorManager.isAndroidUDID(udid) {
            let looksTablet = device.name.localizedCaseInsensitiveContains("ipad")
            if model.chromeProfile.isTablet != looksTablet {
                model.chromeProfile = looksTablet ? .defaultTablet : .defaultPhone
            }
        }
        chromeTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let resolved = SimulatorDeviceChrome.resolve(
                udid: udid, deviceTypeIdentifier: typeID)
            await MainActor.run { [weak self] in
                self?.applyChrome(resolved, to: udid)
            }
        }
    }

    private func applyChrome(_ profile: SimulatorDeviceChromeProfile, to udid: String) {
        guard isPanelOpen, !Task.isCancelled,
            model.selectedDevice?.udid.simulatorKey == udid.simulatorKey else { return }
        var resolved = profile
        if let display = AndroidEmulatorManager.cachedGeometry(for: udid) {
            resolved.androidCamera = display.camera
            resolved.androidCornerRadiiPixels = display.corners ?? resolved.androidSkin?.corners
        }
        onTabletChange?(resolved.isTablet)
        if model.chromeProfile != resolved {
            model.chromeProfile = resolved
            if !model.isAndroid { synchronizePipeline() }
        }
    }

    func currentDeviceUDID() -> String? {
        model.device?.udid
    }

    func scheduleWaitingPlaceholder() {
        waitingPlaceholderTask?.cancel()
        model.showsWaitingPlaceholder = false
        waitingPlaceholderTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, !Task.isCancelled, !self.model.isPresenting, self.model.isActiveBooted else { return }
            self.model.showsWaitingPlaceholder = true
        }
    }
}
