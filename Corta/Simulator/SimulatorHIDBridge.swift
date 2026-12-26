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

/// Zero-dependency runtime bridge to Xcode's Apple-signed `CoreSimulator` and
/// `SimulatorKit` frameworks for injecting live touch, tap, and swipe gestures
/// into booted iOS Simulators.
///
/// Loaded lazily via `dlopen` only when a user or agent performs a gesture, so
/// there are zero link-time private framework dependencies and zero startup cost.
nonisolated final class SimulatorHIDBridge: @unchecked Sendable {
    static let shared = SimulatorHIDBridge()

    enum TouchPhase: Sendable {
        case began
        case moved
        case ended

        var eventType: UInt64 {
            switch self {
            case .began: 1  // NSEvent.EventType.leftMouseDown
            case .moved: 6  // NSEvent.EventType.leftMouseDragged
            case .ended: 2  // NSEvent.EventType.leftMouseUp
            }
        }
    }

    enum HardwareButton: Sendable {
        case home
        case lock
        case volumeUp
        case volumeDown

        var keyCode: UInt32 {
            switch self {
            case .home: 0x0
            case .lock: 0x1
            case .volumeUp: 0x2
            case .volumeDown: 0x3
            }
        }
    }

    typealias IndigoMouseFn = @convention(c) (
        UnsafePointer<CGPoint>,
        UnsafePointer<CGPoint>?,
        UInt32,      // IndigoHIDTarget
        UInt64,      // NSEventType
        CGSize,      // NSSize (screenSize)
        UInt32       // IndigoHIDEdge
    ) -> UnsafeMutableRawPointer?

    typealias IndigoButtonFn = @convention(c) (
        UInt32,
        UInt32,
        UInt32
    ) -> UnsafeMutableRawPointer?

    typealias IndigoHIDArbitraryFn = @convention(c) (
        UInt32,      // IndigoHIDTarget
        UInt32,      // usagePage
        UInt32,      // usage
        UInt32       // IndigoHIDButtonOp (1 = down, 2 = up)
    ) -> UnsafeMutableRawPointer?

    typealias IndigoKeyboardEventFn = @convention(c) (
        AnyObject    // NSEvent
    ) -> UnsafeMutableRawPointer?

    typealias IndigoModifierBitFn = @convention(c) (
        UInt32,      // modifier bit index (16..20)
        UInt32       // 1 = down, 0 = up
    ) -> UnsafeMutableRawPointer?

    struct SendableEventBox: @unchecked Sendable {
        let event: NSEvent
    }

    typealias ObjGetterIMP = @convention(c) (AnyObject, Selector) -> AnyObject?
    typealias UInt32GetterIMP = @convention(c) (AnyObject, Selector) -> UInt32
    typealias UInt64GetterIMP = @convention(c) (AnyObject, Selector) -> UInt64

    typealias EnumScreensIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSArray?, NSError?) -> Void)?
    ) -> Void

    typealias RegisterSetNotifyIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSDictionary?) -> Void)?
    ) -> UInt64

    typealias UnregisterSetNotifyIMP = @convention(c) (
        AnyObject,
        Selector,
        UInt64,
        UnsafeMutablePointer<NSError?>?
    ) -> Bool

    typealias PostDarwinIMP = @convention(c) (
        AnyObject,
        Selector,
        NSString,
        UnsafeMutablePointer<NSError?>?
    ) -> Bool

    typealias SharedCtxIMP = @convention(c) (
        AnyClass, Selector, NSString, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    typealias DefaultSetIMP = @convention(c) (
        AnyObject, Selector, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    typealias AllocIMP = @convention(c) (AnyClass, Selector) -> AnyObject?

    typealias InitHIDIMP = @convention(c) (
        AnyObject, Selector, AnyObject, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    typealias SendHIDIMP = @convention(c) (
        AnyObject,
        Selector,
        UnsafeMutableRawPointer,
        Bool,
        DispatchQueue?,
        (@convention(block) (NSError?) -> Void)?
    ) -> Void

    struct LoadedSymbols {
        let makeMouse: IndigoMouseFn
        let makeButton: IndigoButtonFn?
        let makeHIDArbitrary: IndigoHIDArbitraryFn?
        let makeKeyboardEvent: IndigoKeyboardEventFn?
        let makeModifierBit: IndigoModifierBitFn?
        let deviceSet: AnyObject
        let clientClass: AnyClass
        let sendSel: Selector
        let sendIMP: SendHIDIMP
    }

    struct State {
        var loaded: LoadedSymbols?
        var clients: [String: AnyObject] = [:]
        var touchTargets: [String: UInt32] = [:]
    }

    static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-hid")
    static let fallbackTouchTarget: UInt32 = 0x32
    static let hardwareButtonTarget: UInt32 = 0x33
    static let minMoveIntervalNs: UInt64 = 8_000_000
    static let minTapDwellNs: UInt64 = 45_000_000

    let state = Mutex(State())
    let sendQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-hid")
    let touchQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-touch", qos: .userInteractive)
    let buttonQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-button", qos: .userInteractive)
    let screenEnumQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-screen-enum", qos: .userInteractive)
    let notifyQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-notify", qos: .utility)
    // Accessed strictly on `touchQueue`.
    var lastBeganUptime: UInt64 = 0
    var lastMovedUptime: UInt64 = 0

    /// Normalizes coordinates to `[0, 1] x [0, 1]`. Values already inside
    /// `0...1` are kept as normalized; values `> 1` are divided by `screenSize`
    /// when known.
    static func normalize(x: Double, y: Double, screenSize: CGSize?) -> CGPoint {
        let normX: Double
        let normY: Double
        if x > 1 || y > 1, let screenSize, screenSize.width > 0, screenSize.height > 0 {
            normX = x / Double(screenSize.width)
            normY = y / Double(screenSize.height)
        } else {
            normX = x
            normY = y
        }
        return CGPoint(
            x: min(max(normX, 0), 1),
            y: min(max(normY, 0), 1))
    }

    /// Resolves the active Xcode developer directory, falling back to the
    /// standard `/Applications/Xcode.app/Contents/Developer` location.
    static func resolveDeveloperDirectory() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if process.terminationStatus == 0, !path.isEmpty {
                return path
            }
        }
        return "/Applications/Xcode.app/Contents/Developer"
    }

    /// Drops the cached HID client and touch target for `udid` (for example after shutdown or error).
    func invalidate(udid: String) {
        let key = udid.uppercased()
        state.withLock {
            _ = $0.clients.removeValue(forKey: key)
            _ = $0.touchTargets.removeValue(forKey: key)
        }
        SimulatorDTUHIDClient.shared.invalidate(udid: key)
    }

    /// Caches the `IndigoHIDTarget` computed from the primary `SimScreen`'s `screenID`
    /// (`screenType == 1 || 2 ? 0x1 : screenID | 0x40000000`).
    func setTouchTarget(_ target: UInt32, for udid: String) {
        let key = udid.uppercased()
        state.withLock { $0.touchTargets[key] = target }
    }

    /// Pre-loads `CoreSimulator` + `SimulatorKit` and initializes the HID client
    /// for `udid` off the main thread so the first tap or swipe responds immediately.
    func warmUp(udid: String) {
        let key = udid.uppercased()
        if SimulatorDTUHIDClient.isRequired {
            DispatchQueue.global(qos: .userInitiated).async {
                SimulatorDTUHIDClient.shared.warmUp(udid: key)
            }
            return
        }
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.ensureClient(for: key)
                Self.logger.info("HID client warmed up for \(key, privacy: .public)")
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("HID warm-up failed for \(key, privacy: .public): \(message, privacy: .public)")
            }
        }
    }
}
