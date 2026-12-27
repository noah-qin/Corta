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

    private struct Registration {
        let screen: AnyObject
        let uuid: NSUUID
        var surface: IOSurface?
    }

    private struct StreamState {
        var registrations: [UInt32: Registration] = [:]
        var active: SimulatorIntegratedPanel?
        var stopped = false
        var panelProbe: Task<Void, Never>?
        var panelRevision = 0
    }

    let udid: String
    private let initial: SimulatorIntegratedPanel
    private let streamQueue: DispatchQueue
    private let lock = NSLock()
    private var state = StreamState()
    private let onSurfaceUpdate: @Sendable (IOSurface?, UInt32) -> Void
    private let onFrame: @Sendable () -> Void
    private let onOrientationChange: @Sendable (SimulatorIntegratedPanel) -> Void
    private let onFailure: @Sendable (String) -> Void

    init(
        udid: String,
        initial: SimulatorIntegratedPanel,
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, UInt32) -> Void,
        onFrame: @escaping @Sendable () -> Void,
        onOrientationChange: @escaping @Sendable (SimulatorIntegratedPanel) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.udid = udid.uppercased()
        self.initial = initial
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
        let registrations = lock.withLock {
            state.stopped = true
            state.panelProbe?.cancel()
            state.panelProbe = nil
            defer { state.registrations.removeAll() }
            return state.registrations
        }
        for registration in registrations.values {
            unregister(registration.screen, uuid: registration.uuid)
        }
    }

    private func unregister(_ screen: AnyObject, uuid: NSUUID) {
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
        // Screen IDs only bind the private pixel stream to the public inventory.
        // Backlight, power and private UI orientation do not select a screen.
        let available = list.compactMap { screen -> (AnyObject, UInt32)? in
            guard let id = Self.screenID(screen), initial.integratedIDs.contains(id) else { return nil }
            return (screen, id)
        }
        guard available.contains(where: { $0.1 == initial.id }) else {
            onFailure("The confirmed display has no framebuffer.")
            return
        }
        guard lock.withLock({
            guard !state.stopped else { return false }
            state.active = initial
            return true
        }) else { return }
        SimulatorHIDBridge.shared.setTouchPanel(initial, for: udid)
        for (screen, id) in available {
            registerCallbacks(on: screen, id: id)
        }
        if isFoldable { refreshPanel() }
    }

    private static func screenID(_ screen: AnyObject) -> UInt32? {
        let properties = NSSelectorFromString("screenProperties")
        let identity = NSSelectorFromString("screenID")
        guard screen.responds(to: properties),
            let info = unsafeBitCast(class_getMethodImplementation(type(of: screen), properties),
                                     to: ObjGetterIMP.self)(screen, properties),
            info.responds(to: identity) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt32
        return unsafeBitCast(class_getMethodImplementation(type(of: info), identity),
                             to: Getter.self)(info, identity)
    }
}

nonisolated extension SimulatorScreenStream {
    private func registerCallbacks(on screen: AnyObject, id: UInt32) {
        let selector = NSSelectorFromString(
            "registerScreenCallbacksWithUUID:callbackQueue:frameCallback:"
                + "surfacesChangedCallback:propertiesChangedCallback:")
        guard screen.responds(to: selector) else {
            onFailure("SimScreen does not support registerScreenCallbacks.")
            return
        }
        let uuid = NSUUID()
        guard lock.withLock({
            guard !state.stopped, state.registrations[id] == nil else { return false }
            state.registrations[id] = Registration(screen: screen, uuid: uuid)
            return true
        }) else { return }
        let register = unsafeBitCast(class_getMethodImplementation(type(of: screen), selector),
                                     to: RegisterCallbacksIMP.self)
        register(
            screen, selector, uuid, streamQueue,
            { [weak self] in
                guard let self, self.lock.withLock({ !self.state.stopped && self.state.active?.id == id })
                else { return }
                self.onFrame()
            },
            { [weak self] unmasked, masked in
                self?.replaceSurface(masked ?? unmasked, id: id)
            },
            { [weak self] _ in self?.refreshPanel() })
        if lock.withLock({ state.stopped }) { unregister(screen, uuid: uuid) }
    }

    private func replaceSurface(_ surface: IOSurface?, id: UInt32) {
        let orientation = lock.withLock { () -> UInt32? in
            guard !state.stopped else { return nil }
            state.registrations[id]?.surface = surface
            guard state.active?.id == id else { return nil }
            return state.active?.orientation
        }
        if let orientation { onSurfaceUpdate(surface, orientation) }
    }

    var isFoldable: Bool { initial.integratedIDs.count > 1 }
    var selected: SimulatorIntegratedPanel? { lock.withLock { state.active } }

    // Probe at attach and coalesce changes to display properties. No
    // per-frame commands or idle timer, including on single-screen devices.
    func refreshPanel() {
        lock.withLock {
            guard !state.stopped else { return }
            state.panelProbe?.cancel()
            state.panelRevision &+= 1
            let revision = state.panelRevision
            state.panelProbe = Task { [weak self, udid] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let panel = try? await SimulatorIntegratedPanel.confirmed(udid: udid),
                    !Task.isCancelled else { return }
                self?.streamQueue.async { [weak self] in
                    guard let self, self.lock.withLock({ self.state.panelRevision == revision }) else { return }
                    self.updatePanel(panel)
                }
            }
        }
    }

    func selectPanel(_ panel: SimulatorIntegratedPanel) {
        streamQueue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.state.panelRevision &+= 1
                self.state.panelProbe?.cancel()
            }
            self.updatePanel(panel)
        }
    }

    private func updatePanel(_ panel: SimulatorIntegratedPanel) {
        let change = lock.withLock { () -> (previous: SimulatorIntegratedPanel, surface: IOSurface?)? in
            guard !state.stopped, let previous = state.active,
                let registration = state.registrations[panel.id] else { return nil }
            guard panel != previous, Set(panel.integratedIDs) == Set(initial.integratedIDs) else { return nil }
            state.active = panel
            return (previous, registration.surface)
        }
        guard let change else { return }
        SimulatorHIDBridge.shared.setTouchPanel(panel, for: udid)
        if change.previous.id != panel.id {
            onSurfaceUpdate(change.surface, panel.orientation)
        }
        onOrientationChange(panel)
    }
}
