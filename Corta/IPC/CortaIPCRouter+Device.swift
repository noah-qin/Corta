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
        _ initial: CortaIPCData, device: CortaIPCDevice, pane: String, sidebar: SimulatorSidebarViewController?
    ) async throws -> CortaIPCData {
        var data = initial
        let id = device.udid
        let android = device.platform == "android"
        let recordings = SimulatorRecordings.shared
        data.recordingState = recordings.state(id, owner: pane)
        data.recording = recordings.output(id, owner: pane)
        data.capabilities = ["run", "launch", "screenshot", "tap", "swipe", "home", "text", "key",
                             "rotate", "record", "wait", "inspect", "find", "assert"]
            + (android ? ["back", "foreground", "id"] : (SimulatorAutomation.accessibilityHelper == nil ? [] : ["id"]))
        data.source = android ? "uiautomator" : (SimulatorAutomation.accessibilityHelper
            == nil ? "ocr" : "accessibility")
        let runner = !android && device.state == "Booted" && SimulatorTestRunner.enabled(id)
        let available = runner ? await SimulatorTestRunner.shared.isReady(udid: id) : false
        if available, DiagnosticsEnvironment.xcuiBundle() != nil {
            data.source = "xcui"
            if data.capabilities?.contains("id") != true { data.capabilities?.append("id") }
        }
        if android {
            if AndroidEmulatorManager.metadata(for: id)?.hasHinge == true {
                data.capabilities? += ["fold", "unfold", "hinge"]
            }
            if device.state == "Booted" {
                let size = try await screenSize(id, sidebar: sidebar)
                data.width = Int(size.width)
                data.height = Int(size.height)
                let orientation = await AndroidEmulatorManager.currentOrientation(udid: id)
                data.orientation = orientation.map { String(describing: $0) }
                data.foreground = try await AndroidEmulatorManager.foreground(udid: id)
            }
        } else if device.state == "Booted" {
            // Read pose, dimensions and capabilities from the same snapshot.
            let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
            if SimulatorDTUHIDClient.isRequired { data.capabilities?.append("pinch") }
            if panel.hingeAction != nil {
                data.capabilities? += ["fold", "unfold"]
                if available { data.capabilities?.append("hinge") }
            }
            let size = try await SimulatorAutomation.visibleSize(panel, udid: id)
            data.width = Int(size.width)
            data.height = Int(size.height)
            data.orientation = panel.chassisOrientation.map { String(describing: $0) }
        }
        if let model = sidebar?.model, model.device?.udid == id {
            data.connection = model.nativeDisplayID != nil ? "devicekit" : model.hasLiveStream ? (android
                ? "grpc" : "iosurface") : model.isPolling ? "snapshot" : "offline"
        } else { data.connection = "detached" }
        return data
    }
}

extension CortaIPCRouter {
    static func switchPanel(
        _ device: CortaIPCDevice, opening: Bool, sidebar: SimulatorSidebarViewController?, angle: Int? = nil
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
            guard AndroidEmulatorManager.metadata(for: id)?.hasHinge == true,
                let serial = await AndroidEmulatorManager.resolvedSerial(for: id) else { throw unsupported }
            if let angle {
                try await AndroidEmulatorControl.hinge(Double(angle), serial: serial)
            } else {
                try await AndroidEmulatorControl.setPosture(opening ? .open : .closed, serial: serial)
            }
            return
        }
        if let angle, SimulatorTestRunner.enabled(id), await SimulatorTestRunner.shared.isReady(udid: id) {
            return try await setRunnerAngle(angle, id: id, attached: attached)
        }
        guard angle == nil || angle == 0 || angle == 180 else {
            throw CortaIPCError(code: "UNSUPPORTED",
                message: "Only 0 and 180 degrees are supported without the iOS 27.3+ runner.")
        }
        let active = try await SimulatorIntegratedPanel.confirmed(udid: id)
        guard active.hingeAction != nil else { throw unsupported }
        let panel = try await SimulatorHIDBridge.shared.switchDisplay(
            opening ? .unfold : .fold, udid: id, from: active)
        if let attached, attached.model.device?.udid == id {
            attached.applyDisplay(panel)
            attached.screenStream?.selectPanel(panel)
            if !attached.model.hasLiveStream { attached.refreshPreviewSoon() }
        }
    }

    private static func setRunnerAngle(
        _ angle: Int, id: String, attached: SimulatorSidebarViewController?
    ) async throws {
        // The runner checks for a physical hinge and reads its actual angle.
        // Refresh the digitizer separately. Every CLI gesture reconfirms
        // that route, and the raw overlay stays gated during the refresh.
        attached?.inputSession.cancel()
        attached?.inputSession = SimulatorInputSession()
        attached?.panelTask?.cancel()
        attached?.screenStream?.invalidatePanel()
        do {
            try await SimulatorTestRunner.shared.setAngle(angle, udid: id)
        } catch {
            if attached?.model.device?.udid == id { attached?.screenStream?.refreshPanel(immediate: true) }
            throw error
        }
        await SimulatorPreviewDisplay.shared.invalidate(id)
        if let attached, attached.model.device?.udid == id {
            attached.screenStream?.refreshPanel(immediate: true)
            attached.refreshNativePanel()
            if attached.model.isPolling { attached.refreshPreviewSoon() }
        }
    }

    static func pinch(_ params: CortaIPCParams, device: CortaIPCDevice) async throws {
        guard device.platform != "android", SimulatorDTUHIDClient.isRequired else {
            throw CortaIPCError(code: "UNSUPPORTED", message: "Two-finger input is unavailable on this device.")
        }
        let x = params.x ?? 0.5
        let y = params.y ?? 0.5
        guard let direction = params.operation, ["in", "out"].contains(direction),
            (params.x == nil) == (params.y == nil), (0.1...0.9).contains(x), (0.1...0.9).contains(y),
            params.units == nil || params.units == "normalized" else { throw invalid }
        let panel = try await SimulatorHIDBridge.shared.inputPanel(for: device.udid)
        try await SimulatorDTUHIDClient.shared.pinch(
            udid: device.udid, panel: panel, around: CGPoint(x: x, y: y), outward: direction == "out")
    }
}
