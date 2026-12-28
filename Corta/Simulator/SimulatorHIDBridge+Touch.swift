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
    /// Enqueues a normalized touch event (`0...1`) on the dedicated FIFO touch
    /// queue, coalescing rapid `.moved` events (<18 ms) and enforcing a minimum
    /// 45 ms tap dwell before `.ended` so iOS recognizes quick clicks reliably.
    func enqueueTouch(
        session: SimulatorInputSession, panel: SimulatorIntegratedPanel,
        udid: String,
        normalizedPoint: CGPoint,
        phase: TouchPhase,
        onError: (@Sendable (String) -> Void)? = nil,
        onSuccess: (@Sendable () -> Void)? = nil
    ) {
        let key = udid.uppercased()
        session.queue.async { [weak self] in
            guard let self, !session.isCancelled else { return }
            if phase == .began { session.lift() }
            if phase != .began, session.held?.panel != panel { session.lift(); return }
            let now = DispatchTime.now().uptimeNanoseconds
            switch phase {
            case .began:
                session.lastBeganUptime = now
                session.lastMovedUptime = now
            case .moved:
                if session.lastMovedUptime != 0, now &- session.lastMovedUptime < Self.minMoveIntervalNs {
                    return
                }
                session.lastMovedUptime = now
            case .ended:
                if session.lastBeganUptime != 0 {
                    let elapsed = now &- session.lastBeganUptime
                    if elapsed < Self.minTapDwellNs {
                        let remaining = Self.minTapDwellNs - elapsed
                        Thread.sleep(forTimeInterval: Double(remaining) / 1_000_000_000)
                    }
                }
                session.lastBeganUptime = 0
                session.lastMovedUptime = 0
            }

            do {
                guard !session.isCancelled else { return }
                try self.sendTouch(
                    udid: key,
                    normalizedPoint: normalizedPoint,
                    phase: phase,
                    panel: panel, onAsyncError: onError)
                session.held = phase == .ended ? nil : .init(id: key, panel: panel, point: normalizedPoint)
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
        panel: SimulatorIntegratedPanel? = nil,
        onAsyncError: (@Sendable (String) -> Void)? = nil
    ) throws {
        var point = CGPoint(
            x: min(max(normalizedPoint.x, 0), 1),
            y: min(max(normalizedPoint.y, 0), 1))
        guard let route = panel ?? resolveTouchPanel(for: udid) else {
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "No confirmed input display.")
        }
        if SimulatorDTUHIDClient.isRequired {
            try SimulatorDTUHIDClient.shared.sendTouch(
                udid: udid, point: point, phase: phase, panel: route)
            return
        }
        let (symbols, client) = try ensureClient(for: udid)
        let target = route.touchTarget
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
                    "Touch error \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self?.invalidate(udid: key)
                onAsyncError?(error.localizedDescription)
            }
        }
    }

    /// Performs a tap at `normalizedPoint` (`0...1`).
    func tap(udid: String, normalizedPoint: CGPoint, panel: SimulatorIntegratedPanel) async throws {
        try sendTouch(udid: udid, normalizedPoint: normalizedPoint, phase: .began, panel: panel)
        try? await Task.sleep(for: .milliseconds(45))
        try sendTouch(udid: udid, normalizedPoint: normalizedPoint, phase: .ended, panel: panel)
    }

    /// Performs a smooth swipe from `from` to `to` (`0...1`) over `duration` seconds.
    func swipe(
        udid: String, from: CGPoint, to: CGPoint, duration: Double = 0.28, panel: SimulatorIntegratedPanel
    ) async throws {
        let clampedDuration = min(max(duration, 0.08), 5.0)
        let steps = max(8, min(30, Int((clampedDuration * 50).rounded())))
        let stepNs = UInt64((clampedDuration / Double(steps)) * 1_000_000_000)

        try sendTouch(udid: udid, normalizedPoint: from, phase: .began, panel: panel)
        var held: CGPoint? = from
        defer {
            if let held { try? sendTouch(udid: udid, normalizedPoint: held, phase: .ended, panel: panel) }
        }
        for step in 1..<steps {
            let progress = Double(step) / Double(steps)
            let point = CGPoint(
                x: from.x + (to.x - from.x) * progress,
                y: from.y + (to.y - from.y) * progress)
            try await Task.sleep(nanoseconds: stepNs)
            try sendTouch(udid: udid, normalizedPoint: point, phase: .moved, panel: panel)
            held = point
        }
        try await Task.sleep(nanoseconds: stepNs)
        try sendTouch(udid: udid, normalizedPoint: to, phase: .ended, panel: panel)
        held = nil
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
}

nonisolated extension SimulatorDTUHIDClient {
    /// Both fingers travel in the same digitizer event and use one panel
    /// transform for the whole gesture. Always lift on request cancellation.
    func pinch(udid: String, panel: SimulatorIntegratedPanel, around center: CGPoint, outward: Bool) async throws {
        let radius = min(0.195, 0.8 * min(center.x, 1 - center.x))
        func fingers(_ step: Int, _ phase: SimulatorHIDBridge.TouchPhase) throws {
            let fraction = CGFloat(outward ? step : 30 - step) / 30
            let dx = radius * (0.23 + 0.77 * fraction)
            let left = CGPoint(x: center.x - dx, y: center.y)
            let right = CGPoint(x: center.x + dx, y: center.y)
            try sendTouch(udid: udid, point: panel.digitizerPoint(left),
                second: panel.digitizerPoint(right), phase: phase, panel: panel)
        }
        try Task.checkCancellation()
        try fingers(0, .began)
        var last = 0
        do {
            for step in 1...30 {
                try await Task.sleep(for: .milliseconds(18))
                try fingers(step, step < 30 ? .moved : .ended)
                last = step
            }
        } catch {
            try? fingers(last, .ended)
            throw error
        }
    }
}
