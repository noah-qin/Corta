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

nonisolated extension SimulatorHIDBridge {
    /// Resolves the universal `IndigoHIDTarget` for `udid`'s primary screen
    /// (`screenType == 1 || 2 ? 0x1 : screenID | 0x40000000`), matching `SimulatorKit`.
    func resolveTouchTarget(for udid: String) -> UInt32 {
        let key = udid.uppercased()
        if let cached = state.withLock({ $0.touchTargets[key] }) {
            return cached
        }
        guard let panel = SimulatorIntegratedPanel.preferred(in: panels(for: key)) else {
            return Self.fallbackTouchTarget
        }
        setTouchTarget(panel.touchTarget, for: key)
        return panel.touchTarget
    }

    /// Keep simctl's default on single-display devices. For a foldable,
    /// query the current backlight again even if no sidebar is attached.
    @concurrent func captureDisplayArguments(for udid: String) async -> [String] {
        let screens = panels(for: udid.uppercased()).filter { $0.type == 0 }
        guard screens.count > 1, let active = SimulatorIntegratedPanel.preferred(in: screens) else { return [] }
        setTouchTarget(active.touchTarget, for: udid)
        return ["--display=\(active.id)"]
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
