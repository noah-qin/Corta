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
        guard let device = try? resolvedDevice(for: key) else {
            return Self.fallbackTouchTarget
        }
        let enumSel = NSSelectorFromString("enumerateScreensWithCompletionQueue:completionHandler:")
        guard let adapter = Self.screenAdapter(device, selector: enumSel) else { return Self.fallbackTouchTarget }

        let resultBox = Mutex<UInt32?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        let enumIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: adapter), enumSel),
            to: EnumScreensIMP.self)
        enumIMP(adapter, enumSel, screenEnumQueue) { screens, _ in
            defer { semaphore.signal() }
            guard let list = screens as? [AnyObject], !list.isEmpty else { return }
            let target = Self.touchTarget(in: list)
            resultBox.withLock { $0 = target }
        }
        _ = semaphore.wait(timeout: .now() + .seconds(1))
        if let resolved = resultBox.withLock({ $0 }) {
            state.withLock { $0.touchTargets[key] = resolved }
            Self.logger.info(
                "HID target \(key, privacy: .public): 0x\(String(resolved, radix: 16), privacy: .public)")
            return resolved
        }
        return Self.fallbackTouchTarget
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

    private static func touchTarget(in list: [AnyObject]) -> UInt32? {
        let propsSel = NSSelectorFromString("screenProperties")
        let screenTypeSel = NSSelectorFromString("screenType")
        let screenIDSel = NSSelectorFromString("screenID")

        var chosenProps: AnyObject?
        var chosenType: UInt64 = .max
        for candidate in list {
            guard candidate.responds(to: propsSel),
                let props = unsafeBitCast(
                    class_getMethodImplementation(type(of: candidate), propsSel),
                    to: ObjGetterIMP.self)(candidate, propsSel)
            else { continue }
            let screenType: UInt64 = props.responds(to: screenTypeSel)
                ? unsafeBitCast(
                    class_getMethodImplementation(type(of: props), screenTypeSel),
                    to: UInt64GetterIMP.self)(props, screenTypeSel)
                : .max
            if screenType == 0 {
                chosenProps = props
                chosenType = screenType
                break
            }
            if chosenProps == nil {
                chosenProps = props
                chosenType = screenType
            }
        }
        guard let props = chosenProps else { return nil }
        if chosenType == 1 || chosenType == 2 {
            return 0x1
        }
        guard props.responds(to: screenIDSel) else { return nil }
        let screenID = unsafeBitCast(
            class_getMethodImplementation(type(of: props), screenIDSel),
            to: UInt32GetterIMP.self)(props, screenIDSel)
        return screenID | 0x4000_0000
    }
}
