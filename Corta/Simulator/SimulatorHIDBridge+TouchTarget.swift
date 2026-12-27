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
import CoreGraphics
import CortaIPC
import Darwin
import Foundation
import ObjectiveC
import os
import Synchronization
import XPC

nonisolated extension SimulatorHIDBridge {
    func resolveTouchPanel(for udid: String) -> SimulatorIntegratedPanel? {
        let key = udid.uppercased()
        if let cached = state.withLock({ $0.touchTargets[key] }) {
            return cached
        }
        guard let panel = SimulatorIntegratedPanel.preferred(in: panels(for: key)) else {
            return nil
        }
        setTouchPanel(panel, for: key)
        return panel
    }

    /// Re-read the active digitizer for each CLI gesture. A cached screen
    /// can outlive both an external rotation and a hinge transition.
    @concurrent func inputPanel(for udid: String) async throws -> SimulatorIntegratedPanel {
        if let active = await SimulatorIntegratedPanel.current(udid: udid, timeout: 8) {
            setTouchPanel(active, for: udid)
            return active
        }
        try Task.checkCancellation()
        let builtIn = panels(for: udid.uppercased()).filter { $0.type == 0 }
        guard builtIn.count == 1, let panel = builtIn.first,
            SimctlManager.PhysicalOrientation(rawValue: panel.orientation) != nil else {
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Could not confirm the active display.")
        }
        setTouchPanel(panel, for: udid)
        return panel
    }

    /// Both backlights and the cached digitizer can point to the previous
    /// screen after a late handoff. Only capture a confirmed built-in panel.
    @concurrent func captureDisplayArguments(for udid: String) async throws -> [String] {
        let count = SimulatorDeviceChrome.cachedProfile(udid: udid, deviceTypeIdentifier: nil)?.displays.count
        let active = try await SimulatorIntegratedPanel.capturePanel(
            knownCount: count,
            probe: { await SimulatorIntegratedPanel.current(udid: udid, timeout: 8) },
            multiple: { self.panels(for: udid.uppercased()).filter { $0.type == 0 }.count > 1 })
        guard let active else { return [] }
        setTouchPanel(active, for: udid)
        return ["--display=\(active.id)"]
    }

    /// Verify the active panel even when the guest acknowledges the event.
    @concurrent func changePose(
        _ action: SimulatorHingeAction?, udid: String, target: Int,
        orientation: SimctlManager.PhysicalOrientation, inner: Bool
    ) async -> SimulatorIntegratedPanel? {
        let key = udid.uppercased()
        let builtIn = panels(for: key).filter { $0.type == 0 }
        guard !Task.isCancelled, builtIn.count == 2,
            builtIn.contains(where: { Int($0.id) == target }) else { return nil }
        do {
            // Keep the guest's virtual HID service alive until the switch.
            let value = SimulatorIntegratedPanel.pose(for: orientation, inner: inner)
            let channel = try SimulatorDTUHIDClient.shared.setPose(action, orientation: value, udid: key)
            defer { xpc_connection_cancel(channel) }
            // Two slow CoreDevice requests can consume 16 seconds on a busy
            // host. Allow one more sample, and always verify a correction.
            let deadline = ContinuousClock.now + .seconds(20)
            // DeviceKit reapplies the physical pose as the model settles.
            // An immediate display sample may still refer to the previous frame.
            if action != nil {
                try await Task.sleep(for: .milliseconds(1250))
                try SimulatorDTUHIDClient.shared.setOrientation(value, on: channel)
            }
            var corrections = 0
            var verifyCorrection = false
            repeat {
                verifyCorrection = false
                try await Task.sleep(for: .milliseconds(corrections == 0 ? 300 : 650))
                guard let panel = await SimulatorIntegratedPanel.current(udid: key, timeout: 8),
                    Int(panel.id) == target else { continue }
                try Task.checkCancellation()
                setTouchPanel(panel, for: key)
                guard panel.needsCorrection(to: orientation) else { return panel }

                // The picker can already hold our requested pose while the
                // newly active display is still using the old panel's axes.
                // Anchor it at the observed pose before reissuing the request.
                guard corrections < 2,
                    let actual = SimctlManager.PhysicalOrientation(rawValue: panel.orientation) else { return nil }
                let observed = SimulatorIntegratedPanel.pose(for: actual, inner: inner)
                try SimulatorDTUHIDClient.shared.setOrientation(observed, on: channel)
                try await Task.sleep(for: .milliseconds(180))
                try SimulatorDTUHIDClient.shared.setOrientation(value, on: channel)
                corrections += 1
                verifyCorrection = true
            } while verifyCorrection || ContinuousClock.now < deadline
        } catch {
            return nil
        }
        return nil
    }

    private func panels(for key: String) -> [SimulatorIntegratedPanel] {
        let enumSel = NSSelectorFromString("enumerateScreensWithCompletionQueue:completionHandler:")
        guard let device = try? resolvedDevice(for: key),
            let adapter = Self.screenAdapter(device, selector: enumSel) else { return [] }
        let resultBox = Mutex<[SimulatorIntegratedPanel]>([])
        let semaphore = DispatchSemaphore(value: 0)
        let enumIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: adapter), enumSel),
            to: EnumScreensIMP.self)
        enumIMP(adapter, enumSel, screenEnumQueue) { screens, _ in
            defer { semaphore.signal() }
            guard let list = screens as? [AnyObject] else { return }
            let panels = list.compactMap(SimulatorIntegratedPanel.read)
            resultBox.withLock { $0 = panels }
        }
        _ = semaphore.wait(timeout: .now() + .seconds(1))
        return resultBox.withLock { $0 }
    }

    private static func screenAdapter(_ device: AnyObject, selector enumSel: Selector) -> AnyObject? {
        let ioSel = NSSelectorFromString("io")
        guard device.responds(to: ioSel),
            let deviceIO = unsafeBitCast(
                class_getMethodImplementation(type(of: device), ioSel),
                to: ObjGetterIMP.self)(device, ioSel)
        else { return nil }

        let portsSel = NSSelectorFromString("ioPorts")
        guard deviceIO.responds(to: portsSel),
            let rawPorts = unsafeBitCast(
                class_getMethodImplementation(type(of: deviceIO), portsSel),
                to: ObjGetterIMP.self)(deviceIO, portsSel) as? [AnyObject]
        else { return nil }

        let descSel = NSSelectorFromString("descriptor")
        for port in rawPorts where port.responds(to: descSel) {
            if let desc = unsafeBitCast(
                class_getMethodImplementation(type(of: port), descSel),
                to: ObjGetterIMP.self)(port, descSel),
                desc.responds(to: enumSel)
            {
                return desc
            }
        }
        return nil
    }
}
