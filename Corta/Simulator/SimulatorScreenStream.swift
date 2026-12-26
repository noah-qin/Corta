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
import CoreImage
import CortaIPC
import CoreVideo
import Foundation
import IOSurface
import Metal
import ObjectiveC
import os
import QuartzCore
import SwiftUI

/// Connects directly to a booted iOS Simulator's primary `SimScreen` over
/// `CoreSimulator`'s `SimScreenAdapter` XPC proxy to receive zero-copy
/// `IOSurface` framebuffer updates and 60 FPS frame notifications.
///
/// All `ROCKRemoteProxy` calls go through `class_getMethodImplementation` IMPs
/// because remote proxies are not KVC-compliant, and all `@convention(block)`
/// callback types are optional to avoid Swift `@noescape` block traps.
nonisolated final class SimulatorScreenStream: @unchecked Sendable {
    static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-stream")

    private typealias ObjGetterIMP = @convention(c) (AnyObject, Selector) -> AnyObject?
    private typealias UInt32GetterIMP = @convention(c) (AnyObject, Selector) -> UInt32
    private typealias UInt64GetterIMP = @convention(c) (AnyObject, Selector) -> UInt64
    private typealias EnumScreensIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSArray?, NSError?) -> Void)?
    ) -> Void
    private typealias RegisterCallbacksIMP = @convention(c) (
        AnyObject,
        Selector,
        NSUUID,
        DispatchQueue,
        (@convention(block) () -> Void)?,
        (@convention(block) (IOSurface?, IOSurface?) -> Void)?,
        (@convention(block) (AnyObject?) -> Void)?
    ) -> Void
    private typealias UnregisterCallbacksIMP = @convention(c) (
        AnyObject,
        Selector,
        NSUUID
    ) -> Void

    private struct StreamState {
        var screen: AnyObject?
        var registrationUUID: NSUUID?
        var latestSurface: IOSurface?
        var uiOrientation: UInt32 = 1
        var stopped = false
    }

    let udid: String
    private let streamQueue: DispatchQueue
    private let lock = NSLock()
    private var state = StreamState()
    private let onSurfaceUpdate: @Sendable (IOSurface?, UInt32) -> Void
    private let onFrame: @Sendable () -> Void
    private let onOrientationChange: @Sendable (UInt32) -> Void
    private let onFailure: @Sendable (String) -> Void

    init(
        udid: String,
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, UInt32) -> Void,
        onFrame: @escaping @Sendable () -> Void,
        onOrientationChange: @escaping @Sendable (UInt32) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.udid = udid.uppercased()
        self.streamQueue = DispatchQueue(
            label: "dev.noahqin.Corta.sim-stream.\(udid.prefix(8))",
            qos: .userInteractive)
        self.onSurfaceUpdate = onSurfaceUpdate
        self.onFrame = onFrame
        self.onOrientationChange = onOrientationChange
        self.onFailure = onFailure
    }

    deinit {
        stop()
    }

    func start() {
        let udid = self.udid
        streamQueue.async { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ self.state.stopped }) { return }
            do {
                try self.connect(udid: udid)
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("Screen stream failed for \(udid, privacy: .public): \(message, privacy: .public)")
                if !self.lock.withLock({ self.state.stopped }) {
                    self.onFailure(message)
                }
            }
        }
    }

    func stop() {
        let target: (AnyObject, NSUUID)? = lock.withLock {
            state.stopped = true
            guard let screen = state.screen, let uuid = state.registrationUUID else {
                state.screen = nil
                state.registrationUUID = nil
                state.latestSurface = nil
                return nil
            }
            state.screen = nil
            state.registrationUUID = nil
            state.latestSurface = nil
            return (screen, uuid)
        }
        guard let (screen, uuid) = target else { return }
        let unregSel = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        guard screen.responds(to: unregSel) else { return }
        let unregIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: screen), unregSel),
            to: UnregisterCallbacksIMP.self)
        unregIMP(screen, unregSel, uuid)
        Self.logger.info("Unregistered screen stream for \(self.udid, privacy: .public)")
    }

    private func connect(udid: String) throws {
        let rawPorts = try ioPorts(udid: udid)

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
        guard let adapter else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "SimScreenAdapter port was not found.")
        }

        let enumIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: adapter), enumSel),
            to: EnumScreensIMP.self)

        enumIMP(adapter, enumSel, streamQueue) { [weak self] screens, error in
            guard let self else { return }
            if self.lock.withLock({ self.state.stopped }) { return }
            if let error {
                Self.logger.error(
                    "Screens error \(udid, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self.onFailure(error.localizedDescription)
                return
            }
            guard let list = screens as? [AnyObject], !list.isEmpty else {
                self.onFailure("No simulator screens were reported.")
                return
            }

            self.attachPrimaryScreen(list)
        }
    }

    private func ioPorts(udid: String) throws -> [AnyObject] {
        let device = try SimulatorHIDBridge.shared.resolvedDevice(for: udid)

        let ioSel = NSSelectorFromString("io")
        guard device.responds(to: ioSel),
            let deviceIO = unsafeBitCast(
                class_getMethodImplementation(type(of: device), ioSel),
                to: ObjGetterIMP.self)(device, ioSel)
        else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "Simulator device IO interface is unavailable.")
        }

        let portsSel = NSSelectorFromString("ioPorts")
        guard deviceIO.responds(to: portsSel),
            let rawPorts = unsafeBitCast(
                class_getMethodImplementation(type(of: deviceIO), portsSel),
                to: ObjGetterIMP.self)(deviceIO, portsSel) as? [AnyObject]
        else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "Simulator IO ports are unavailable.")
        }
        return rawPorts
    }

    private func attachPrimaryScreen(_ list: [AnyObject]) {
        let propsSel = NSSelectorFromString("screenProperties")
        let screenTypeSel = NSSelectorFromString("screenType")

        var chosen: AnyObject?
        var chosenType: UInt64 = .max
        var chosenProps: AnyObject?
        var initialOrientation: UInt32 = 1
        for candidate in list {
            let props = candidate.responds(to: propsSel)
                ? unsafeBitCast(
                    class_getMethodImplementation(type(of: candidate), propsSel),
                    to: ObjGetterIMP.self)(candidate, propsSel)
                : nil
            let screenType: UInt64 = {
                guard let props, props.responds(to: screenTypeSel) else { return .max }
                return unsafeBitCast(
                    class_getMethodImplementation(type(of: props), screenTypeSel),
                    to: UInt64GetterIMP.self)(props, screenTypeSel)
            }()
            if screenType == 0 {
                chosen = candidate
                chosenType = screenType
                chosenProps = props
                initialOrientation = orientation(of: props)
                break
            }
        }
        let screen = chosen ?? list[0]
        if chosen == nil,
            screen.responds(to: propsSel),
            let props = unsafeBitCast(
                class_getMethodImplementation(type(of: screen), propsSel),
                to: ObjGetterIMP.self)(screen, propsSel)
        {
            chosenProps = props
            if props.responds(to: screenTypeSel) {
                chosenType = unsafeBitCast(
                    class_getMethodImplementation(type(of: props), screenTypeSel),
                    to: UInt64GetterIMP.self)(props, screenTypeSel)
            }
            initialOrientation = orientation(of: props)
        }

        if let props = chosenProps { configureTouch(props, chosenType: chosenType) }
        registerCallbacks(on: screen, initialOrientation: initialOrientation)
    }

    private func orientation(of props: AnyObject?) -> UInt32 {
        let selector = NSSelectorFromString("uiOrientation")
        guard let props, props.responds(to: selector) else { return 1 }
        return unsafeBitCast(
            class_getMethodImplementation(type(of: props), selector),
            to: UInt32GetterIMP.self)(props, selector)
    }

    private func configureTouch(_ props: AnyObject, chosenType: UInt64) {
        let screenIDSel = NSSelectorFromString("screenID")
        let touchTarget: UInt32?
        if chosenType == 1 || chosenType == 2 {
            touchTarget = 0x1
        } else if props.responds(to: screenIDSel) {
            let screenID = unsafeBitCast(
                class_getMethodImplementation(type(of: props), screenIDSel),
                to: UInt32GetterIMP.self)(props, screenIDSel)
            touchTarget = screenID | 0x4000_0000
        } else {
            touchTarget = nil
        }
        if let touchTarget {
            SimulatorHIDBridge.shared.setTouchTarget(touchTarget, for: udid)
            Self.logger.info(
                "Touch target for \(self.udid, privacy: .public) = \(touchTarget)")
        }
    }

}

nonisolated extension SimulatorScreenStream {
    private func registerCallbacks(on screen: AnyObject, initialOrientation: UInt32) {
        let regSel = NSSelectorFromString(
            "registerScreenCallbacksWithUUID:callbackQueue:frameCallback:"
                + "surfacesChangedCallback:propertiesChangedCallback:")
        guard screen.responds(to: regSel) else {
            onFailure("SimScreen does not support registerScreenCallbacks.")
            return
        }

        let uuid = NSUUID()
        let shouldProceed = lock.withLock { () -> Bool in
            guard !state.stopped else { return false }
            state.screen = screen
            state.registrationUUID = uuid
            state.uiOrientation = initialOrientation
            return true
        }
        guard shouldProceed else { return }

        let regIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: screen), regSel),
            to: RegisterCallbacksIMP.self)
        let orientSel = NSSelectorFromString("uiOrientation")

        regIMP(
            screen,
            regSel,
            uuid,
            streamQueue,
            { [weak self] in
                guard let self, !self.lock.withLock({ self.state.stopped }) else { return }
                self.onFrame()
            },
            { [weak self] unmasked, masked in
                self?.replaceSurface(masked ?? unmasked)
            },
            { [weak self] props in
                guard let self, let props, props.responds(to: orientSel) else { return }
                let orientation = unsafeBitCast(
                    class_getMethodImplementation(type(of: props), orientSel),
                    to: UInt32GetterIMP.self)(props, orientSel)
                let changed = self.lock.withLock { () -> Bool in
                    guard !self.state.stopped, self.state.uiOrientation != orientation else { return false }
                    self.state.uiOrientation = orientation
                    return true
                }
                if changed { self.onOrientationChange(orientation) }
            }
        )
        Self.logger.info("IOSurface connected \(self.udid, privacy: .public) (orientation=\(initialOrientation))")
    }

    private func replaceSurface(_ surface: IOSurface?) {
        let orientation = lock.withLock { () -> UInt32? in
            guard !state.stopped else { return nil }
            state.latestSurface = surface
            return state.uiOrientation
        }
        guard let orientation else { return }
        onSurfaceUpdate(surface, orientation)
    }
}
