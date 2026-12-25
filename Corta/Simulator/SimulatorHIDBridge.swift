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

    private typealias IndigoMouseFn = @convention(c) (
        UnsafePointer<CGPoint>,
        UnsafePointer<CGPoint>?,
        UInt32,      // IndigoHIDTarget
        UInt64,      // NSEventType
        CGSize,      // NSSize (screenSize)
        UInt32       // IndigoHIDEdge
    ) -> UnsafeMutableRawPointer?

    private typealias IndigoButtonFn = @convention(c) (
        UInt32,
        UInt32,
        UInt32
    ) -> UnsafeMutableRawPointer?

    private typealias IndigoHIDArbitraryFn = @convention(c) (
        UInt32,      // IndigoHIDTarget
        UInt32,      // usagePage
        UInt32,      // usage
        UInt32       // IndigoHIDButtonOp (1 = down, 2 = up)
    ) -> UnsafeMutableRawPointer?

    private typealias IndigoKeyboardEventFn = @convention(c) (
        AnyObject    // NSEvent
    ) -> UnsafeMutableRawPointer?

    private typealias IndigoModifierBitFn = @convention(c) (
        UInt32,      // modifier bit index (16..20)
        UInt32       // 1 = down, 0 = up
    ) -> UnsafeMutableRawPointer?

    private struct SendableEventBox: @unchecked Sendable {
        let event: NSEvent
    }

    private typealias ObjGetterIMP = @convention(c) (AnyObject, Selector) -> AnyObject?
    private typealias UInt32GetterIMP = @convention(c) (AnyObject, Selector) -> UInt32
    private typealias UInt64GetterIMP = @convention(c) (AnyObject, Selector) -> UInt64

    private typealias EnumScreensIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSArray?, NSError?) -> Void)?
    ) -> Void

    private typealias RegisterSetNotifyIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSDictionary?) -> Void)?
    ) -> UInt64

    private typealias UnregisterSetNotifyIMP = @convention(c) (
        AnyObject,
        Selector,
        UInt64,
        UnsafeMutablePointer<NSError?>?
    ) -> Bool

    private typealias PostDarwinIMP = @convention(c) (
        AnyObject,
        Selector,
        NSString,
        UnsafeMutablePointer<NSError?>?
    ) -> Bool

    private typealias SharedCtxIMP = @convention(c) (
        AnyClass, Selector, NSString, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    private typealias DefaultSetIMP = @convention(c) (
        AnyObject, Selector, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    private typealias AllocIMP = @convention(c) (AnyClass, Selector) -> AnyObject?

    private typealias InitHIDIMP = @convention(c) (
        AnyObject, Selector, AnyObject, UnsafeMutablePointer<NSError?>?
    ) -> AnyObject?

    private typealias SendHIDIMP = @convention(c) (
        AnyObject,
        Selector,
        UnsafeMutableRawPointer,
        Bool,
        DispatchQueue?,
        (@convention(block) (NSError?) -> Void)?
    ) -> Void

    private struct LoadedSymbols {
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

    private struct State {
        var loaded: LoadedSymbols?
        var clients: [String: AnyObject] = [:]
        var touchTargets: [String: UInt32] = [:]
    }

    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-hid")
    private static let fallbackTouchTarget: UInt32 = 0x32
    private static let hardwareButtonTarget: UInt32 = 0x33
    private static let minMoveIntervalNs: UInt64 = 8_000_000
    private static let minTapDwellNs: UInt64 = 45_000_000

    private let state = Mutex(State())
    private let sendQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-hid")
    private let touchQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-touch", qos: .userInteractive)
    private let buttonQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-button", qos: .userInteractive)
    private let screenEnumQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-screen-enum", qos: .userInteractive)
    private let notifyQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-notify", qos: .utility)
    // Accessed strictly on `touchQueue`.
    private var lastBeganUptime: UInt64 = 0
    private var lastMovedUptime: UInt64 = 0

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

    /// Enqueues a normalized touch event (`0...1`) on the dedicated FIFO touch
    /// queue, coalescing rapid `.moved` events (<18 ms) and enforcing a minimum
    /// 45 ms tap dwell before `.ended` so iOS recognizes quick clicks reliably.
    func enqueueTouch(
        udid: String,
        normalizedPoint: CGPoint,
        phase: TouchPhase,
        onError: (@Sendable (String) -> Void)? = nil,
        onSuccess: (@Sendable () -> Void)? = nil
    ) {
        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            switch phase {
            case .began:
                self.lastBeganUptime = now
                self.lastMovedUptime = now
            case .moved:
                if self.lastMovedUptime != 0, now &- self.lastMovedUptime < Self.minMoveIntervalNs {
                    return
                }
                self.lastMovedUptime = now
            case .ended:
                if self.lastBeganUptime != 0 {
                    let elapsed = now &- self.lastBeganUptime
                    if elapsed < Self.minTapDwellNs {
                        let remaining = Self.minTapDwellNs - elapsed
                        Thread.sleep(forTimeInterval: Double(remaining) / 1_000_000_000)
                    }
                }
                self.lastBeganUptime = 0
                self.lastMovedUptime = 0
            }

            do {
                try self.sendTouch(
                    udid: key,
                    normalizedPoint: normalizedPoint,
                    phase: phase,
                    onAsyncError: onError)
                onSuccess?()
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("enqueueTouch failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Sends a single normalized touch event (`0...1`) to the booted simulator `udid`.
    func sendTouch(
        udid: String,
        normalizedPoint: CGPoint,
        phase: TouchPhase,
        onAsyncError: (@Sendable (String) -> Void)? = nil
    ) throws {
        var point = CGPoint(
            x: min(max(normalizedPoint.x, 0), 1),
            y: min(max(normalizedPoint.y, 0), 1))
        if SimulatorDTUHIDClient.isRequired {
            try SimulatorDTUHIDClient.shared.sendTouch(
                udid: udid, point: point, phase: phase)
            return
        }
        let (symbols, client) = try ensureClient(for: udid)
        let target = resolveTouchTarget(for: udid)
        let screenSize = CGSize(width: 1, height: 1)
        guard let message = symbols.makeMouse(
            &point, nil, target, phase.eventType, screenSize, 0)
        else {
            // Rapid `.moved` events can legitimately be coalesced (<16 ms).
            if phase == .moved { return }
            let message = "Failed to build simulator touch event."
            Self.logger.error("IndigoHIDMessageForMouseNSEvent returned nil for phase \(phase.eventType)")
            throw CortaIPCError(code: "HID_EVENT_FAILED", message: message)
        }
        let key = udid.uppercased()
        symbols.sendIMP(client, symbols.sendSel, message, true, sendQueue) { [weak self] error in
            if let error {
                Self.logger.error(
                    "sendWithMessage failed for \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self?.invalidate(udid: key)
                onAsyncError?(error.localizedDescription)
            }
        }
    }

    /// Performs a tap at `normalizedPoint` (`0...1`).
    func tap(udid: String, normalizedPoint: CGPoint) async throws {
        try sendTouch(udid: udid, normalizedPoint: normalizedPoint, phase: .began)
        try? await Task.sleep(for: .milliseconds(45))
        try sendTouch(udid: udid, normalizedPoint: normalizedPoint, phase: .ended)
    }

    /// Performs a smooth swipe from `from` to `to` (`0...1`) over `duration` seconds.
    func swipe(udid: String, from: CGPoint, to: CGPoint, duration: Double = 0.28) async throws {
        let clampedDuration = min(max(duration, 0.08), 5.0)
        let steps = max(8, min(30, Int((clampedDuration * 50).rounded())))
        let stepNs = UInt64((clampedDuration / Double(steps)) * 1_000_000_000)

        try sendTouch(udid: udid, normalizedPoint: from, phase: .began)
        for step in 1..<steps {
            let t = Double(step) / Double(steps)
            let point = CGPoint(
                x: from.x + (to.x - from.x) * t,
                y: from.y + (to.y - from.y) * t)
            try? await Task.sleep(nanoseconds: stepNs)
            try sendTouch(udid: udid, normalizedPoint: point, phase: .moved)
        }
        try? await Task.sleep(nanoseconds: stepNs)
        try sendTouch(udid: udid, normalizedPoint: to, phase: .ended)
    }

    /// Resolves and returns the underlying `SimDevice` proxy for `udid`,
    /// lazily loading `CoreSimulator` and `SimulatorKit` if needed.
    func resolvedDevice(for udid: String) throws -> AnyObject {
        let key = udid.uppercased()
        return try state.withLock { state in
            let symbols = try Self.ensureLoaded(state: &state)
            return try Self.lookupDevice(key: key, udid: udid, in: symbols)
        }
    }

    /// Returns the `.simdevicetype` bundle path for `udid` when CoreSimulator is available.
    func deviceTypeBundlePath(for udid: String) -> String? {
        guard let device = try? resolvedDevice(for: udid) else { return nil }
        let deviceTypeSel = NSSelectorFromString("deviceType")
        guard device.responds(to: deviceTypeSel),
            let deviceType = unsafeBitCast(
                class_getMethodImplementation(type(of: device), deviceTypeSel),
                to: ObjGetterIMP.self)(device, deviceTypeSel)
        else { return nil }
        let bundleSel = NSSelectorFromString("bundle")
        guard deviceType.responds(to: bundleSel),
            let bundle = unsafeBitCast(
                class_getMethodImplementation(type(of: deviceType), bundleSel),
                to: ObjGetterIMP.self)(deviceType, bundleSel)
        else { return nil }
        let pathSel = NSSelectorFromString("bundlePath")
        guard bundle.responds(to: pathSel),
            let path = unsafeBitCast(
                class_getMethodImplementation(type(of: bundle), pathSel),
                to: ObjGetterIMP.self)(bundle, pathSel) as? String
        else { return nil }
        return path
    }

    /// Registers a `SimDeviceSet` notification handler so external boots, shutdowns,
    /// creations, and deletions (from DeviceHub, Xcode, or `simctl`) notify Corta in real time.
    func registerDeviceSetObserver(
        onChange: @escaping @Sendable () -> Void,
        completion: @escaping @Sendable (UInt64?) -> Void
    ) {
        notifyQueue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            let symbols: LoadedSymbols
            do {
                symbols = try self.state.withLock { try Self.ensureLoaded(state: &$0) }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("Failed to load CoreSimulator for device observer: \(message, privacy: .public)")
                completion(nil)
                return
            }
            let regSel = NSSelectorFromString("registerNotificationHandlerOnQueue:handler:")
            guard symbols.deviceSet.responds(to: regSel) else {
                Self.logger.error("SimDeviceSet does not respond to registerNotificationHandlerOnQueue:handler:")
                completion(nil)
                return
            }
            let regIMP = unsafeBitCast(
                class_getMethodImplementation(type(of: symbols.deviceSet), regSel),
                to: RegisterSetNotifyIMP.self)
            let token = regIMP(symbols.deviceSet, regSel, self.notifyQueue) { _ in
                onChange()
            }
            Self.logger.info("Registered SimDeviceSet notification observer (token=\(token))")
            completion(token != 0 ? token : nil)
        }
    }

    /// Unregisters a previously registered `SimDeviceSet` notification observer.
    func unregisterDeviceSetObserver(_ token: UInt64) {
        guard token != 0 else { return }
        notifyQueue.async { [weak self] in
            guard let self,
                let symbols = self.state.withLock({ $0.loaded })
            else { return }
            let unregSel = NSSelectorFromString("unregisterNotificationHandler:error:")
            guard symbols.deviceSet.responds(to: unregSel) else { return }
            let unregIMP = unsafeBitCast(
                class_getMethodImplementation(type(of: symbols.deviceSet), unregSel),
                to: UnregisterSetNotifyIMP.self)
            var error: NSError?
            _ = unregIMP(symbols.deviceSet, unregSel, token, &error)
            Self.logger.info("Unregistered SimDeviceSet notification observer (token=\(token))")
        }
    }

    /// Sends a hardware button click (down, brief dwell, up) using the generic
    /// HID usage page / usage pair from Apple's device chrome metadata.
    func pressHIDUsage(
        udid: String,
        usagePage: UInt32,
        usage: UInt32,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        let queue = SimulatorDTUHIDClient.isRequired ? buttonQueue : touchQueue
        queue.async { [weak self] in
            guard let self else { return }
            if SimulatorDTUHIDClient.isRequired {
                do {
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: true)
                    Thread.sleep(forTimeInterval: 0.025)
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: false)
                } catch {
                    let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    Self.logger.error("pressHIDUsage failed for \(key, privacy: .public): \(message, privacy: .public)")
                    onError?(message)
                }
                return
            }
            self.setHIDUsage(udid: key, usagePage: usagePage, usage: usage, down: true, onError: onError)
            Thread.sleep(forTimeInterval: 0.025)
            self.setHIDUsage(udid: key, usagePage: usagePage, usage: usage, down: false, onError: onError)
        }
    }

    /// Holds or releases a hardware button so the shell control can track
    /// mouse-down / mouse-up, including long-press.
    func setHIDUsage(
        udid: String,
        usagePage: UInt32,
        usage: UInt32,
        down: Bool,
        onError: (@Sendable (String) -> Void)? = nil,
        onSuccess: (@Sendable () -> Void)? = nil
    ) {
        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                if SimulatorDTUHIDClient.isRequired {
                    try SimulatorDTUHIDClient.shared.setButton(
                        udid: key, usagePage: usagePage, usage: usage, down: down)
                    onSuccess?()
                    return
                }
                let (symbols, client) = try self.ensureClient(for: key)
                guard let message = Self.makeHIDButtonMessage(
                    symbols: symbols, usagePage: usagePage, usage: usage, op: down ? 1 : 2)
                else {
                    throw CortaIPCError(
                        code: "HID_EVENT_FAILED",
                        message: "Failed to build hardware button \(down ? "down" : "up") event (\(usagePage), \(usage)).")
                }
                symbols.sendIMP(client, symbols.sendSel, message, true, self.sendQueue) { [weak self] error in
                    if let error {
                        Self.logger.error(
                            "HID button \(down ? "down" : "up", privacy: .public) failed for \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        self?.invalidate(udid: key)
                        onError?(error.localizedDescription)
                    } else {
                        onSuccess?()
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("setHIDUsage failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Sends a hardware button click (down, brief dwell, up) on the FIFO touch queue.
    func pressButton(
        udid: String,
        button: HardwareButton,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let pair: (UInt32, UInt32) = switch button {
        case .home: (12, 64)
        case .lock: (12, 48)
        case .volumeUp: (12, 233)
        case .volumeDown: (12, 234)
        }
        pressHIDUsage(udid: udid, usagePage: pair.0, usage: pair.1, onError: onError)
    }

    private static func makeHIDButtonMessage(
        symbols: LoadedSymbols,
        usagePage: UInt32,
        usage: UInt32,
        op: UInt32
    ) -> UnsafeMutableRawPointer? {
        if usagePage == 12 && usage == 48 {
            return symbols.makeButton?(0x1, op, hardwareButtonTarget)
        }
        if usagePage == 12 && usage == 64 {
            return symbols.makeButton?(0x0, op, hardwareButtonTarget)
        }
        if let makeArbitrary = symbols.makeHIDArbitrary {
            return makeArbitrary(hardwareButtonTarget, usagePage, usage, op)
        }
        if usagePage == 12 && usage == 233 {
            return symbols.makeButton?(0x2, op, hardwareButtonTarget)
        }
        if usagePage == 12 && usage == 234 {
            return symbols.makeButton?(0x3, op, hardwareButtonTarget)
        }
        return nil
    }

    /// Resolves the universal `IndigoHIDTarget` for `udid`'s primary screen
    /// (`screenType == 1 || 2 ? 0x1 : screenID | 0x40000000`), matching `SimulatorKit`.
    private func resolveTouchTarget(for udid: String) -> UInt32 {
        let key = udid.uppercased()
        if let cached = state.withLock({ $0.touchTargets[key] }) {
            return cached
        }
        guard let device = try? resolvedDevice(for: key) else {
            return Self.fallbackTouchTarget
        }
        let ioSel = NSSelectorFromString("io")
        guard device.responds(to: ioSel),
            let io = unsafeBitCast(
                class_getMethodImplementation(type(of: device), ioSel),
                to: ObjGetterIMP.self)(device, ioSel)
        else { return Self.fallbackTouchTarget }

        let portsSel = NSSelectorFromString("ioPorts")
        guard io.responds(to: portsSel),
            let rawPorts = unsafeBitCast(
                class_getMethodImplementation(type(of: io), portsSel),
                to: ObjGetterIMP.self)(io, portsSel) as? [AnyObject]
        else { return Self.fallbackTouchTarget }

        let descSel = NSSelectorFromString("descriptor")
        let enumSel = NSSelectorFromString("enumerateScreensWithCompletionQueue:completionHandler:")
        var adapter: AnyObject?
        for port in rawPorts where port.responds(to: descSel) {
            if let desc = unsafeBitCast(
                class_getMethodImplementation(type(of: port), descSel),
                to: ObjGetterIMP.self)(port, descSel),
                desc.responds(to: enumSel)
            {
                adapter = desc
                break
            }
        }
        guard let adapter else { return Self.fallbackTouchTarget }

        let resultBox = Mutex<UInt32?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        let enumIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: adapter), enumSel),
            to: EnumScreensIMP.self)
        enumIMP(adapter, enumSel, screenEnumQueue) { screens, _ in
            defer { semaphore.signal() }
            guard let list = screens as? [AnyObject], !list.isEmpty else { return }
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
            guard let props = chosenProps else { return }
            if chosenType == 1 || chosenType == 2 {
                resultBox.withLock { $0 = 0x1 }
                return
            }
            guard props.responds(to: screenIDSel) else { return }
            let screenID = unsafeBitCast(
                class_getMethodImplementation(type(of: props), screenIDSel),
                to: UInt32GetterIMP.self)(props, screenIDSel)
            resultBox.withLock { $0 = screenID | 0x4000_0000 }
        }
        _ = semaphore.wait(timeout: .now() + .seconds(1))
        if let resolved = resultBox.withLock({ $0 }) {
            state.withLock { $0.touchTargets[key] = resolved }
            Self.logger.info(
                "Resolved touch target for \(key, privacy: .public): 0x\(String(resolved, radix: 16), privacy: .public)")
            return resolved
        }
        return Self.fallbackTouchTarget
    }

    /// Returns the on-disk CoreSimulator data directory for `udid`.
    func deviceDataDirectoryURL(for udid: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(udid.uppercased())", isDirectory: true)
    }

    /// Forwards a macOS `.keyDown` or `.keyUp` `NSEvent` into the booted simulator.
    func sendKeyEvent(
        udid: String,
        event: NSEvent,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        let box = SendableEventBox(event: event)
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                let (symbols, client) = try self.ensureClient(for: key)
                guard let makeKeyboardEvent = symbols.makeKeyboardEvent else {
                    throw CortaIPCError(
                        code: "HID_UNAVAILABLE",
                        message: "SimulatorKit does not export IndigoHIDMessageForKeyboardNSEvent.")
                }
                guard let msg = makeKeyboardEvent(box.event) else { return }
                symbols.sendIMP(client, symbols.sendSel, msg, true, self.sendQueue) { [weak self] error in
                    if let error {
                        Self.logger.error(
                            "Keyboard event failed for \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        self?.invalidate(udid: key)
                        onError?(error.localizedDescription)
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("sendKeyEvent failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Forwards modifier key state transitions (`CapsLock`, `Shift`, `Control`,
    /// `Option`, `Command`) into the booted simulator.
    func sendModifierChange(
        udid: String,
        previousFlags: NSEvent.ModifierFlags,
        currentFlags: NSEvent.ModifierFlags,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let mappings: [(NSEvent.ModifierFlags, UInt32)] = [
            (.capsLock, 16),
            (.shift, 17),
            (.control, 18),
            (.option, 19),
            (.command, 20),
        ]
        var transitions: [(bit: UInt32, isDown: Bool)] = []
        for (flag, bit) in mappings {
            let wasDown = previousFlags.contains(flag)
            let isDown = currentFlags.contains(flag)
            if wasDown != isDown {
                transitions.append((bit: bit, isDown: isDown))
            }
        }
        guard !transitions.isEmpty else { return }

        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                let (symbols, client) = try self.ensureClient(for: key)
                guard let makeModifierBit = symbols.makeModifierBit else { return }
                for transition in transitions {
                    guard let msg = makeModifierBit(transition.bit, transition.isDown ? 1 : 0) else { continue }
                    symbols.sendIMP(client, symbols.sendSel, msg, true, self.sendQueue) { [weak self] error in
                        if let error {
                            Self.logger.error(
                                "Modifier event failed for \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                            self?.invalidate(udid: key)
                            onError?(error.localizedDescription)
                        }
                    }
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("sendModifierChange failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Posts a Darwin notification inside the booted simulator via `CoreSimulator`.
    func postDarwinNotification(
        udid: String,
        name: String,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let key = udid.uppercased()
        touchQueue.async { [weak self] in
            guard let self else { return }
            do {
                let device = try self.resolvedDevice(for: key)
                let postSel = NSSelectorFromString("postDarwinNotification:error:")
                guard device.responds(to: postSel) else {
                    throw CortaIPCError(
                        code: "HID_UNAVAILABLE",
                        message: "SimDevice does not support postDarwinNotification:error:.")
                }
                let postIMP = unsafeBitCast(
                    class_getMethodImplementation(type(of: device), postSel),
                    to: PostDarwinIMP.self)
                var error: NSError?
                let ok = postIMP(device, postSel, name as NSString, &error)
                if !ok {
                    let message = error?.localizedDescription ?? "Failed to post \(name)."
                    Self.logger.error(
                        "postDarwinNotification(\(name, privacy: .public)) failed for \(key, privacy: .public): \(message, privacy: .public)")
                    onError?(message)
                }
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error(
                    "postDarwinNotification(\(name, privacy: .public)) failed for \(key, privacy: .public): \(message, privacy: .public)")
                onError?(message)
            }
        }
    }

    /// Triggers a simulated shake gesture via `com.apple.UIKit.SimulatorShake`.
    func shake(udid: String, onError: (@Sendable (String) -> Void)? = nil) {
        postDarwinNotification(udid: udid, name: "com.apple.UIKit.SimulatorShake", onError: onError)
    }

    // MARK: - Runtime loading & client cache

    private static func ensureLoaded(state: inout State) throws -> LoadedSymbols {
        if let existing = state.loaded {
            return existing
        }
        let symbols = try loadSymbols()
        state.loaded = symbols
        return symbols
    }

    private static func lookupDevice(key: String, udid: String, in symbols: LoadedSymbols) throws -> AnyObject {
        let rawDevices = symbols.deviceSet.value(forKey: "devicesByUDID")
        let device: AnyObject?
        if let devicesByUDID = rawDevices as? [UUID: AnyObject],
            let targetUUID = UUID(uuidString: key)
        {
            device = devicesByUDID[targetUUID]
        } else if let dict = rawDevices as? NSDictionary {
            if let nsUUID = NSUUID(uuidString: key), let found = dict.object(forKey: nsUUID) {
                device = found as AnyObject
            } else if let found = dict.object(forKey: key as NSString) {
                device = found as AnyObject
            } else {
                device = nil
            }
        } else {
            device = nil
        }
        guard let device else {
            logger.error("Simulator \(key, privacy: .public) not found in devicesByUDID")
            throw CortaIPCError(
                code: "DEVICE_NOT_FOUND",
                message: "Simulator \(udid) was not found in CoreSimulator.")
        }
        return device
    }

    private func ensureClient(for udid: String) throws -> (LoadedSymbols, AnyObject) {
        let key = udid.uppercased()
        return try state.withLock { state in
            let symbols = try Self.ensureLoaded(state: &state)

            if let cached = state.clients[key] {
                return (symbols, cached)
            }

            let device = try Self.lookupDevice(key: key, udid: udid, in: symbols)

            let allocSel = NSSelectorFromString("alloc")
            let initSel = NSSelectorFromString("initWithDevice:error:")
            let allocIMP = unsafeBitCast(
                class_getMethodImplementation(object_getClass(symbols.clientClass), allocSel),
                to: AllocIMP.self)
            let initIMP = unsafeBitCast(
                class_getMethodImplementation(symbols.clientClass, initSel),
                to: InitHIDIMP.self)

            var error: NSError?
            guard let rawClient = allocIMP(symbols.clientClass, allocSel),
                let client = initIMP(rawClient, initSel, device, &error)
            else {
                let message = error?.localizedDescription ?? "Failed to initialize simulator HID client."
                Self.logger.error("initWithDevice:error: failed for \(key, privacy: .public): \(message, privacy: .public)")
                throw CortaIPCError(
                    code: "HID_INIT_FAILED",
                    message: message)
            }
            state.clients[key] = client
            return (symbols, client)
        }
    }

    private static func loadSymbols() throws -> LoadedSymbols {
        let coreSimPath = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
        guard dlopen(coreSimPath, RTLD_NOW) != nil else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            logger.error("dlopen CoreSimulator failed: \(reason, privacy: .public)")
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: "Could not load CoreSimulator.framework: \(reason)")
        }

        let devDir = resolveDeveloperDirectory()
        let simKitCandidates = [
            URL(fileURLWithPath: devDir)
                .deletingLastPathComponent()
                .appendingPathComponent("SharedFrameworks/SimulatorKit.framework/SimulatorKit").path,
            URL(fileURLWithPath: devDir)
                .appendingPathComponent("Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit").path,
            "/Applications/Xcode.app/Contents/SharedFrameworks/SimulatorKit.framework/SimulatorKit",
            "/Applications/Xcode.app/Contents/Developer/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit",
        ]
        var simKitHandle: UnsafeMutableRawPointer?
        for candidate in simKitCandidates where FileManager.default.fileExists(atPath: candidate) {
            if let handle = dlopen(candidate, RTLD_NOW) {
                simKitHandle = handle
                break
            }
        }
        guard let simKitHandle else {
            let reason = dlerror().map { String(cString: $0) } ?? "SimulatorKit.framework not found"
            logger.error("dlopen SimulatorKit failed: \(reason, privacy: .public)")
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: "Could not load SimulatorKit.framework: \(reason)")
        }

        guard let mouseSym = dlsym(simKitHandle, "IndigoHIDMessageForMouseNSEvent") else {
            logger.error("dlsym IndigoHIDMessageForMouseNSEvent missing")
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: "SimulatorKit does not export IndigoHIDMessageForMouseNSEvent.")
        }
        let makeMouse = unsafeBitCast(mouseSym, to: IndigoMouseFn.self)
        let makeButton = dlsym(simKitHandle, "IndigoHIDMessageForButton").map {
            unsafeBitCast($0, to: IndigoButtonFn.self)
        }
        let makeHIDArbitrary = dlsym(simKitHandle, "IndigoHIDMessageForHIDArbitrary").map {
            unsafeBitCast($0, to: IndigoHIDArbitraryFn.self)
        }
        let makeKeyboardEvent = dlsym(simKitHandle, "IndigoHIDMessageForKeyboardNSEvent").map {
            unsafeBitCast($0, to: IndigoKeyboardEventFn.self)
        }
        let makeModifierBit = dlsym(simKitHandle, "IndigoHIDMessageForModifierKeyBit").map {
            unsafeBitCast($0, to: IndigoModifierBitFn.self)
        }

        guard let ctxClass: AnyClass = NSClassFromString("SimServiceContext"),
            let clientClass: AnyClass =
                NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient")
                ?? NSClassFromString("SimDeviceLegacyHIDClient")
        else {
            logger.error("SimServiceContext or SimDeviceLegacyHIDClient class not found")
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: "Required CoreSimulator or SimulatorKit classes were not found.")
        }

        let sharedSel = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
        let sharedIMP = unsafeBitCast(
            class_getMethodImplementation(object_getClass(ctxClass), sharedSel),
            to: SharedCtxIMP.self)
        var error: NSError?
        guard let context = sharedIMP(ctxClass, sharedSel, devDir as NSString, &error) else {
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: error?.localizedDescription ?? "Failed to create SimServiceContext.")
        }

        let setSel = NSSelectorFromString("defaultDeviceSetWithError:")
        let setIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: context), setSel),
            to: DefaultSetIMP.self)
        guard let deviceSet = setIMP(context, setSel, &error) else {
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: error?.localizedDescription ?? "Failed to load default simulator device set.")
        }

        let sendSel = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
        let sendIMP = unsafeBitCast(
            class_getMethodImplementation(clientClass, sendSel),
            to: SendHIDIMP.self)

        return LoadedSymbols(
            makeMouse: makeMouse,
            makeButton: makeButton,
            makeHIDArbitrary: makeHIDArbitrary,
            makeKeyboardEvent: makeKeyboardEvent,
            makeModifierBit: makeModifierBit,
            deviceSet: deviceSet,
            clientClass: clientClass,
            sendSel: sendSel,
            sendIMP: sendIMP)
    }
}
