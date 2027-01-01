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
import Darwin
import Foundation
import IOKit
import ObjectiveC
import os
import Synchronization
import XPC

/// Host-side client for the simulator `dtuhidd` HID services. CoreSimulator
/// 1155.4 and later drop legacy Indigo messages, so touch and hardware
/// buttons travel as plain XPC dictionaries to the guest daemon.
nonisolated final class SimulatorDTUHIDClient: @unchecked Sendable {
    static let shared = SimulatorDTUHIDClient()

    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-hid")
    private enum Slot: String {
        case digitizer = "com.apple.coredevice.feature.remote.hid.digitizer"
        case button = "com.apple.coredevice.feature.remote.hid.button"
        case pose = "com.apple.coredevice.feature.remote.hid.vendordefined"
    }

    private struct Channel {
        let gate = NSLock()
        var connection: xpc_connection_t?
    }

    private struct Connections: @unchecked Sendable {
        var channels: [Slot: Channel] = [:]
        var contactDown = false
        var activeEdge: UInt64 = 0
        var activeTarget: UInt64 = 0
    }

    private let state = Mutex<[String: Connections]>([:])

    static var isRequired: Bool {
        coreSimulatorVersion() >= 1155
    }

    /// Maps a normalized `[0, 1] x [0, 1]` contact point to
    /// `CoreDevice.DigitizerEdge` raw values:
    /// `0` = none, `1` = top, `2` = left, `3` = bottom, `4` = right.
    static func detectEdge(for point: CGPoint, threshold: CGFloat = 0.06) -> UInt64 {
        let clampedX = min(max(point.x, 0), 1)
        let clampedY = min(max(point.y, 0), 1)
        let candidates: [(edge: UInt64, distance: CGFloat)] = [
            (1, clampedY),
            (2, clampedX),
            (3, 1 - clampedY),
            (4, 1 - clampedX),
        ]
        guard let nearest = candidates.min(by: { $0.distance < $1.distance }),
            nearest.distance <= threshold
        else { return 0 }
        return nearest.edge
    }

    func warmUp(udid: String) {
        let key = udid.uppercased()
        for slot in [Slot.digitizer, .button] {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                do {
                    _ = try self.connection(for: key, slot: slot, warming: true)
                } catch {
                    let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    Self.logger.error("HID warm-up failed \(key, privacy: .public): \(message, privacy: .public)")
                }
            }
        }
    }

    func invalidate(udid: String) {
        let key = udid.uppercased()
        let connections = state.withLock { $0.removeValue(forKey: key) }
        guard let connections else { return }
        for channel in connections.channels.values {
            if let connection = channel.connection { xpc_connection_cancel(connection) }
        }
    }

    func sendTouch(
        udid: String, point: CGPoint, second: CGPoint? = nil, phase: SimulatorHIDBridge.TouchPhase,
        panel: SimulatorIntegratedPanel
    ) throws {
        let key = udid.uppercased()
        guard let connection = try connection(for: key, slot: .digitizer)
        else { throw CancellationError() }
        // Pin a gesture to the panel where it began, even if the hinge
        // crosses the threshold while a finger is still down.
        let target = panel.digitizerTarget
        let (eventType, edge, screen) = state.withLock { store in
            var connections = store[key] ?? Connections()
            let type: UInt64
            let edge: UInt64
            switch phase {
            case .began:
                if !connections.contactDown {
                    connections.activeEdge = second == nil ? Self.detectEdge(for: point) : 0
                    connections.activeTarget = target
                    type = 0
                } else {
                    type = 1
                }
                connections.contactDown = true
                edge = connections.activeEdge
            case .moved:
                type = 1
                connections.contactDown = true
                edge = connections.activeEdge
            case .ended:
                type = 2
                edge = connections.activeEdge
                connections.contactDown = false
                connections.activeEdge = 0
            }
            store[key] = connections
            return (type, edge, connections.activeTarget)
        }
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(payload, "pointOne", Self.contact(point))
        if let second { xpc_dictionary_set_value(payload, "pointTwo", Self.contact(second)) }
        xpc_dictionary_set_uint64(payload, "eventType", eventType)
        xpc_dictionary_set_uint64(payload, "edge", edge)
        xpc_dictionary_set_uint64(payload, "target", screen)
        send(
            connection,
            messageType: "IndigoDigitizerEvent",
            feature: Slot.digitizer.rawValue,
            payload: payload)
    }

    private static func contact(_ point: CGPoint) -> xpc_object_t {
        let dict = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_double(dict, "x", point.x)
        xpc_dictionary_set_double(dict, "y", point.y)
        return dict
    }

    func setButton(
        udid: String, usagePage: UInt32, usage: UInt32, down: Bool,
        beforeSend: () throws -> Void = {}
    ) throws {
        let key = udid.uppercased()
        guard let connection = try connection(for: key, slot: .button)
        else { throw CancellationError() }
        // A first handshake may outlive the originating keyboard session.
        try beforeSend()
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(payload, "usagePage", UInt64(usagePage))
        xpc_dictionary_set_uint64(payload, "usageCode", UInt64(usage))
        xpc_dictionary_set_uint64(payload, "state", down ? 1 : 2)
        send(
            connection,
            messageType: usagePage == 7 ? "IndigoKeyboardButtonEvent" : "IndigoButtonEvent",
            feature: Slot.button.rawValue,
            payload: payload)
    }

    private func invalidateSlot(_ slot: Slot, for udid: String, source: ObjectIdentifier) {
        let removed = state.withLock { store -> xpc_connection_t? in
            guard var connections = store[udid], let current = connections.channels[slot]?.connection,
                ObjectIdentifier(current) == source else { return nil }
            connections.channels[slot]?.connection = nil
            if slot == .digitizer {
                connections.contactDown = false
                connections.activeEdge = 0
            }
            store[udid] = connections
            return current
        }
        if let removed { xpc_connection_cancel(removed) }
    }

    private func cachedConnection(for udid: String, slot: Slot) -> xpc_connection_t? {
        state.withLock { store in
            store[udid]?.channels[slot]?.connection
        }
    }

    private func connection(
        for udid: String, slot: Slot, warming: Bool = false
    ) throws -> xpc_connection_t? {
        if let existing = cachedConnection(for: udid, slot: slot) { return existing }
        // Only serialize the handshake for this device and service. Never
        // hold the connection store's lock while waiting for the guest.
        let gate = state.withLock { store -> NSLock in
            if let gate = store[udid]?.channels[slot]?.gate { return gate }
            let channel = Channel()
            store[udid, default: Connections()].channels[slot] = channel
            return channel.gate
        }
        if warming {
            guard gate.try() else { return nil }
        } else {
            gate.lock()
        }
        defer { gate.unlock() }
        if let existing = cachedConnection(for: udid, slot: slot) { return existing }
        let created = try connect(udid: udid, slot: slot)
        do {
            try confirmLiveness(created, feature: slot.rawValue)
        } catch {
            xpc_connection_cancel(created)
            throw error
        }
        let installed = install(created, slot: slot, udid: udid, gate: gate)
        guard installed else {
            xpc_connection_cancel(created)
            throw CancellationError()
        }
        return created
    }

    private func install(_ connection: xpc_connection_t, slot: Slot, udid: String, gate: NSLock) -> Bool {
        state.withLock { store in
            guard store[udid]?.channels[slot]?.gate === gate else { return false }
            store[udid]?.channels[slot]?.connection = connection
            return true
        }
    }
}

nonisolated extension SimulatorDTUHIDClient {
    private func connect(udid: String, slot: Slot) throws -> xpc_connection_t {
        let service = slot.rawValue
        let device = try SimulatorHIDBridge.shared.resolvedDevice(for: udid)
        let lookupSel = NSSelectorFromString("lookup:error:")
        guard device.responds(to: lookupSel) else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Simulator cannot look up \(service).")
        }
        typealias LookupIMP = @convention(c) (
            AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?
        ) -> mach_port_t
        let lookupIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: device), lookupSel),
            to: LookupIMP.self)
        var error: NSError?
        let port = lookupIMP(device, lookupSel, service as NSString, &error)
        guard port != MACH_PORT_NULL else {
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: error?.localizedDescription ?? "Simulator did not vend \(service).")
        }

        guard let handle = dlopen(nil, RTLD_NOW) else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Could not resolve simulator XPC symbols.")
        }
        typealias EndpointFromPort = @convention(c) (mach_port_t, UInt64, UInt64) -> Unmanaged<AnyObject>?
        typealias ConnectionFromEndpoint = @convention(c) (xpc_object_t) -> Unmanaged<AnyObject>?
        typealias EnableSim2Host = @convention(c) (xpc_connection_t) -> Void
        guard let endpointSym = dlsym(handle, "xpc_endpoint_create_mach_port_4sim"),
            let connectionSym = dlsym(handle, "xpc_connection_create_from_endpoint"),
            let enableSym = dlsym(handle, "xpc_connection_enable_sim2host_4sim")
        else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Simulator XPC symbols are missing.")
        }
        let endpointFromPort = unsafeBitCast(endpointSym, to: EndpointFromPort.self)
        let connectionFromEndpoint = unsafeBitCast(connectionSym, to: ConnectionFromEndpoint.self)
        let enableSim2Host = unsafeBitCast(enableSym, to: EnableSim2Host.self)
        guard let endpoint = endpointFromPort(port, 0, 0)?.takeRetainedValue() as? xpc_object_t,
            let typed = connectionFromEndpoint(endpoint)?.takeRetainedValue() as? xpc_connection_t
        else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Could not open \(service).")
        }
        enableSim2Host(typed)
        let source = ObjectIdentifier(typed)
        xpc_connection_set_event_handler(typed) { [weak self] event in
            if xpc_get_type(event) == XPC_TYPE_ERROR {
                self?.invalidateSlot(slot, for: udid, source: source)
            }
        }
        xpc_connection_resume(typed)
        return typed
    }

    /// Reconnecting for every hinge or rotation can stall the third
    /// handshake while DeviceKit is attached. Share only this device’s
    /// pose channel and discard it on invalidation or an XPC error.
    func setHinge(_ hinge: SimulatorHingeAction, udid: String) throws {
        try vendorControl("hinge-slider-control", type: "range", value: hinge.rawValue, udid: udid)
    }

    @concurrent func preparePoseChannel(udid: String) async throws {
        try Task.checkCancellation()
        _ = try connection(for: udid.uppercased(), slot: .pose)
    }

    @concurrent func restorePose(_ pose: SimulatorNativePose, udid: String) async throws {
        let angle = switch pose {
        case .closed: 0
        case .partial: 130
        case .open: 180
        }
        try vendorControl("hinge-slider-control", type: "range", value: angle, udid: udid)
    }

    func setChassis(_ pose: SimctlManager.PhysicalOrientation, udid: String) throws {
        let value = switch pose {
        case .portrait: "portrait"
        case .landscapeRight: "landscape-right"
        case .portraitUpsideDown: "pud"
        case .landscapeLeft: "landscape-left"
        }
        try vendorControl("orientation-picker-control", type: "enum", value: value, udid: udid)
    }

    private func vendorControl(
        _ source: String, type: String, value: Any, udid: String
    ) throws {
        try Task.checkCancellation()
        let payload = try vendorPayload(source, type: type, value: value)
        guard let channel = try connection(for: udid.uppercased(), slot: .pose) else { throw CancellationError() }
        try Task.checkCancellation()
        send(channel, messageType: "IndigoVendorDefinedEvent", feature: Slot.pose.rawValue, payload: payload)
    }

    private func vendorPayload(_ source: String, type: String, value: Any) throws -> xpc_object_t {
        let control: NSDictionary = [
            "provider": "com.apple.Virtualization.VirtualMachines",
            "source": source, "type": type, "value": value,
        ]
        guard let data = IOCFSerialize(control, UInt(kIOCFSerializeToBinary)) as Data?, !data.isEmpty else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Cannot encode simulator control.")
        }
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(payload, "usagePage", 0xff61)
        xpc_dictionary_set_uint64(payload, "usage", 0x5b)
        xpc_dictionary_set_uint64(payload, "version", 0)
        data.withUnsafeBytes { bytes in
            xpc_dictionary_set_data(payload, "data", bytes.baseAddress, bytes.count)
        }
        return payload
    }

    private func confirmLiveness(_ connection: xpc_connection_t, feature: String, timeout: Double = 4) throws {
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(payload, "usageCode", 0)
        xpc_dictionary_set_uint64(payload, "state", 2)
        let message = envelope(
            messageType: "IndigoKeyboardButtonEvent",
            feature: feature,
            payload: payload,
            barrier: true)
        let semaphore = DispatchSemaphore(value: 0)
        let replied = Mutex(false)
        let queue = DispatchQueue.global(qos: .userInitiated)
        xpc_connection_send_message_with_reply(connection, message, queue) { reply in
            if xpc_get_type(reply) == XPC_TYPE_DICTIONARY {
                replied.withLock { $0 = true }
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        guard replied.withLock({ $0 }) else {
            throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Simulator HID service \(feature) did not answer.")
        }
    }

    private func send(
        _ connection: xpc_connection_t,
        messageType: String,
        feature: String,
        payload: xpc_object_t
    ) {
        xpc_connection_send_message(
            connection,
            envelope(messageType: messageType, feature: feature, payload: payload, barrier: false))
    }

    private func envelope(
        messageType: String,
        feature: String,
        payload: xpc_object_t,
        barrier: Bool
    ) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(message, "messageType", messageType)
        xpc_dictionary_set_bool(message, "isBarrier", barrier)
        xpc_dictionary_set_string(message, "featureIdentifier", feature)
        xpc_dictionary_set_value(message, "payload", payload)
        return message
    }

    private static func coreSimulatorVersion() -> Double {
        let paths = [
            "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/version.plist",
            "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/version.plist",
            "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Resources/Info.plist",
        ]
        for path in paths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let version = plist["CFBundleShortVersionString"] as? String
                    ?? plist["CFBundleVersion"] as? String,
                let value = Double(version.split(separator: ".").prefix(2).joined(separator: "."))
                    ?? Double(version)
            else { continue }
            return value
        }
        return 0
    }
}
