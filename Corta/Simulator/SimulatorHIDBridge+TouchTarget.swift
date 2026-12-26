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

    /// Keep simctl's default on single-display devices. For a foldable,
    /// query the active display even if no sidebar is attached.
    @concurrent func captureDisplayArguments(for udid: String) async -> [String] {
        let screens = panels(for: udid.uppercased()).filter { $0.type == 0 }
        guard screens.count > 1 else { return [] }
        let confirmed = await SimulatorIntegratedPanel.current(udid: udid)
        guard let active = confirmed ?? SimulatorIntegratedPanel.preferred(in: screens) else { return [] }
        setTouchPanel(active, for: udid)
        return ["--display=\(active.id)"]
    }

    /// Verify the active panel even when the guest acknowledges the event.
    @concurrent func changeHinge(
        _ action: SimulatorHingeAction, udid: String, target: Int
    ) async -> SimulatorIntegratedPanel? {
        let key = udid.uppercased()
        let builtIn = panels(for: key).filter { $0.type == 0 }
        guard !Task.isCancelled, builtIn.count == 2,
            builtIn.contains(where: { Int($0.id) == target }) else { return nil }
        do {
            // Keep the guest's virtual HID service alive until the switch.
            let channel = try SimulatorDTUHIDClient.shared.setHinge(action, udid: key)
            defer { xpc_connection_cancel(channel) }
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                try await Task.sleep(for: .milliseconds(300))
                if let panel = await SimulatorIntegratedPanel.current(udid: key), Int(panel.id) == target {
                    setTouchPanel(panel, for: key)
                    return panel
                }
            } while ContinuousClock.now < deadline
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
