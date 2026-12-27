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

import CoreGraphics
import CortaIPC
import Foundation
import ObjectiveC

/// SimScreen power alone cannot distinguish the two built-in displays.
/// Both can be powered while only one backlight is active.
nonisolated struct SimulatorIntegratedPanel: Sendable, Equatable {
    let id: UInt32
    let type: UInt64
    let orientation: UInt32
    let lit: Bool
    var nativeSize: CGSize?
    var rotationLocked = false

    func needsCorrection(to requested: SimctlManager.PhysicalOrientation) -> Bool {
        !rotationLocked && orientation != requested.rawValue
    }

    var visibleSize: CGSize? {
        guard let nativeSize, let rotation = SimctlManager.PhysicalOrientation(rawValue: orientation) else {
            return nil
        }
        return rotation.isLandscape ? CGSize(width: nativeSize.height, height: nativeSize.width) : nativeSize
    }

    /// CLI coordinates are relative to the visible screenshot. HID expects
    /// the digitizer's unrotated axes. The sidebar already transforms events
    /// through its native view and must not apply this conversion again.
    func digitizerPoint(_ visible: CGPoint) -> CGPoint {
        switch SimctlManager.PhysicalOrientation(rawValue: orientation) {
        case .portrait, nil: visible
        case .landscapeRight: CGPoint(x: visible.y, y: 1 - visible.x)
        case .portraitUpsideDown: CGPoint(x: 1 - visible.x, y: 1 - visible.y)
        case .landscapeLeft: CGPoint(x: 1 - visible.y, y: visible.x)
        }
    }

    /// Device Hub's pose picker is relative to the cover. The inner
    /// digitizer and framebuffer have a quarter-turn offset from it.
    static func pose(for display: SimctlManager.PhysicalOrientation, inner: Bool) -> String {
        switch inner ? display.rotated(.left) : display {
        case .portrait: "portrait"
        case .landscapeRight: "landscape-right"
        case .portraitUpsideDown: "pud"
        case .landscapeLeft: "landscape-left"
        }
    }

    var touchTarget: UInt32 {
        type == 1 || type == 2 ? 1 : id | 0x4000_0000
    }

    /// dtuhidd uses zero for the main digitizer and an untagged
    /// screen ID for secondary integrated panels.
    var digitizerTarget: UInt64 {
        type == 0 && id > 1 ? UInt64(id) : 0
    }

    static func preferred(in screens: [Self]) -> Self? {
        screens.first { $0.type == 0 && $0.lit }
            ?? screens.first { $0.type == 0 }
            ?? screens.first
    }

    /// On Duo, SimScreen.backlight may continue to report the cover as
    /// lit after unfolding. CoreDevice reports which display is active,
    /// including its own orientation (different from device orientation).
    static func current(udid: String, timeout: Double = 4) async -> Self? {
        let arguments = ["devicectl", "device", "info", "displays", "--device", udid, "--json-output", "-", "--quiet"]
        guard let output = try? await SimctlManager.runXcrun(arguments, timeoutSeconds: timeout),
            output.status == 0 else { return nil }
        return activeDisplay(in: output.stdout)
    }

    static func capturePanel(
        knownCount: Int?, probe: () async -> Self?, multiple: () -> Bool
    ) async throws -> Self? {
        // Known single-screen snapshot polling never launches devicectl.
        guard knownCount != 1 else { return nil }
        if let current = await probe() { return current }
        try Task.checkCancellation()
        guard (knownCount ?? 0) > 1 || multiple() else { return nil }
        guard let retry = await probe() else {
            try Task.checkCancellation()
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Could not confirm the active display.")
        }
        return retry
    }

    static func activeDisplay(in data: Data) -> Self? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let result = root["result"] as? [String: Any],
            let displays = result["displays"] as? [[String: Any]] else { return nil }
        let active = displays.filter { display in
            let type = display["type"] as? [String: Any]
            return type?["integrated"] != nil && display["active"] as? Bool == true
        }
        guard active.count == 1, let display = active.first, let id = display["displayId"] as? UInt32,
            let angle = display["currentOrientation"] as? String else { return nil }
        let orientations: [String: UInt32] = ["rot0": 1, "rot90": 3, "rot180": 2, "rot270": 4]
        guard let orientation = orientations[angle] else { return nil }
        var panel = Self(id: id, type: 0, orientation: orientation, lit: true)
        let pose = result["orientation"] as? [String: Any]
        panel.rotationLocked = pose?["currentDeviceOrientationLocked"] as? Bool == true
        if let size = display["nativeSize"] as? [Int], size.count == 2,
            size.allSatisfy({ (1...16_384).contains($0) }) {
            panel.nativeSize = CGSize(width: size[0], height: size[1])
        }
        return panel
    }

    static func read(_ screen: AnyObject) -> Self? {
        object(screen, property: "screenProperties").flatMap(readProperties)
    }

    static func readProperties(_ properties: AnyObject) -> Self? {
        guard let id = number(properties, property: "screenID") else { return nil }
        let typeSelector = NSSelectorFromString("screenType")
        typealias TypeGetter = @convention(c) (AnyObject, Selector) -> UInt64
        let type = properties.responds(to: typeSelector)
            ? unsafeBitCast(class_getMethodImplementation(Swift.type(of: properties), typeSelector),
                            to: TypeGetter.self)(properties, typeSelector)
            : .max
        let light = object(properties, property: "backlight").flatMap { number($0, property: "state") }
        return Self(id: id, type: type, orientation: number(properties, property: "uiOrientation") ?? 1,
                    lit: light.map { Int32(bitPattern: $0) == 2 } ?? false)
    }

    private static func number(_ obj: AnyObject, property: String) -> UInt32? {
        let selector = NSSelectorFromString(property)
        guard obj.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
        return unsafeBitCast(class_getMethodImplementation(Swift.type(of: obj), selector),
                             to: Getter.self)(obj, selector)
    }

    private static func object(_ obj: AnyObject, property: String) -> AnyObject? {
        let selector = NSSelectorFromString(property)
        guard obj.responds(to: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> AnyObject?
        return unsafeBitCast(class_getMethodImplementation(Swift.type(of: obj), selector),
                             to: Getter.self)(obj, selector)
    }
}
