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

import CortaIPC
import Foundation

extension CortaIPCRouter {
    static func status(
        _ initial: CortaIPCData, device: CortaIPCDevice, pane: String, sidebar: SimulatorSidebarViewController?,
        canCapture: Bool
    ) async throws -> CortaIPCData {
        var data = initial
        let id = device.udid
        let android = device.platform == "android"
        if canCapture {
            let recordings = SimulatorRecordings.shared
            data.recordingState = recordings.state(id, owner: pane)
            data.recording = recordings.output(id, owner: pane)
        }
        data.capabilities = ["run", "launch", "screenshot", "tap", "swipe", "home", "text", "key",
                             "rotate", "record", "wait", "inspect", "find", "assert"]
            + (android ? ["back", "foreground", "id"] : (SimulatorAutomation.accessibilityHelper == nil ? [] : ["id"]))
        if await supportsHinge(device, sidebar: sidebar) { data.capabilities? += ["fold", "unfold"] }
        data.source = android ? "uiautomator" : (SimulatorAutomation.accessibilityHelper
            == nil ? "ocr" : "accessibility")
        if canCapture, device.state == "Booted" {
            let size = try await screenSize(id, sidebar: sidebar, canCapture: canCapture)
            data.width = Int(size.width)
            data.height = Int(size.height)
            let orientation = android ? await AndroidEmulatorManager.currentOrientation(udid: id)
                : await SimctlManager.currentOrientation(udid: id)
            data.orientation = orientation.map { String(describing: $0) }
            if android { data.foreground = try await AndroidEmulatorManager.foreground(udid: id) }
        }
        if let model = sidebar?.model, model.device?.udid == id {
            data.connection = model.hasLiveStream ? (android
                ? "grpc" : "iosurface") : model.isPolling ? "snapshot" : "offline"
        } else { data.connection = "detached" }
        return data
    }
}

extension CortaIPCRouter {
    private static func supportsHinge(
        _ device: CortaIPCDevice, sidebar: SimulatorSidebarViewController?
    ) async -> Bool {
        if device.platform == "android" {
            return AndroidEmulatorManager.metadata(for: device.udid)?.hasHinge == true
        }
        return await integratedDisplays(device.udid, sidebar: sidebar).count == 2
    }

    private static func integratedDisplays(
        _ id: String, sidebar: SimulatorSidebarViewController?
    ) async -> [Int] {
        if let model = sidebar?.model, model.device?.udid == id, model.isDualScreenIOS {
            return model.chromeProfile.displays.map(\.screenID)
        }
        return await Task.detached(priority: .userInitiated) {
            SimulatorDeviceChrome.resolve(udid: id, deviceTypeIdentifier: nil).displays.map(\.screenID)
        }.value
    }

    static func switchPanel(
        _ device: CortaIPCDevice, opening: Bool, sidebar: SimulatorSidebarViewController?
    ) async throws {
        let id = device.udid
        let unsupported = CortaIPCError(code: "UNSUPPORTED_DEVICE", message: "No supported hinge on this device.")
        let recordings = SimulatorRecordings.shared
        try recordings.beginDisplayChange(id)
        defer { recordings.endDisplayChange(id) }
        let attached = sidebar?.model.device?.udid == id ? sidebar : nil
        guard attached?.model.isChangingHinge != true else {
            throw CortaIPCError(code: "DEVICE_BUSY", message: "Hinge is moving.")
        }
        attached?.model.isChangingHinge = true
        defer {
            if attached?.model.device?.udid == id { attached?.model.isChangingHinge = false }
        }
        if device.platform == "android" {
            guard await supportsHinge(device, sidebar: attached),
                let serial = await AndroidEmulatorManager.resolvedSerial(for: id) else { throw unsupported }
            try await AndroidEmulatorControl.setPosture(opening ? .open : .closed, serial: serial)
            return
        }
        let ids = await integratedDisplays(id, sidebar: attached)
        guard ids.count == 2 else { throw unsupported }
        let failure = CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Could not confirm the active display.")
        guard let active = await SimulatorIntegratedPanel.current(udid: id),
            let orientation = SimctlManager.PhysicalOrientation(rawValue: active.orientation) else { throw failure }
        let target = ids[opening ? 1 : 0]
        if Int(active.id) == target { return }
        guard let panel = await SimulatorHIDBridge.shared.changePose(
            opening ? .unfold : .fold, udid: id, target: target, orientation: orientation, inner: opening
        ) else { throw failure }
        if let attached, attached.model.device?.udid == id {
            attached.screenStream?.selectPanel(panel)
            attached.syncOrientation(SimctlManager.PhysicalOrientation(rawValue: panel.orientation) ?? orientation)
        }
    }
}
