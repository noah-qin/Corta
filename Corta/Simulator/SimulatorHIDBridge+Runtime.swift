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
    // MARK: - Runtime loading & client cache

    static func ensureLoaded(state: inout State) throws -> LoadedSymbols {
        if let existing = state.loaded {
            return existing
        }
        let symbols = try loadSymbols()
        state.loaded = symbols
        return symbols
    }

    static func lookupDevice(key: String, udid: String, in symbols: LoadedSymbols) throws -> AnyObject {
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

    func ensureClient(for udid: String) throws -> (LoadedSymbols, AnyObject) {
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
                Self.logger.error("HID init failed \(key, privacy: .public): \(message, privacy: .public)")
                throw CortaIPCError(
                    code: "HID_INIT_FAILED",
                    message: message)
            }
            state.clients[key] = client
            return (symbols, client)
        }
    }

    private static func loadSymbols() throws -> LoadedSymbols {
        let devDir = resolveDeveloperDirectory()
        let simKitHandle = try loadSimulatorKit(devDir: devDir)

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

        let deviceSet = try defaultDeviceSet(ctxClass: ctxClass, devDir: devDir)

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

    private static func loadSimulatorKit(devDir: String) throws -> UnsafeMutableRawPointer {
        let coreSimPath = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
        guard dlopen(coreSimPath, RTLD_NOW) != nil else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown error"
            logger.error("dlopen CoreSimulator failed: \(reason, privacy: .public)")
            throw CortaIPCError(
                code: "HID_UNAVAILABLE",
                message: "Could not load CoreSimulator.framework: \(reason)")
        }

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
        return simKitHandle
    }

    private static func defaultDeviceSet(ctxClass: AnyClass, devDir: String) throws -> AnyObject {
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
        return deviceSet
    }
}
