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
        var candidates: [UInt32: AnyObject] = [:]
        var active: SimulatorIntegratedPanel?
        var paused = false
        var verified = false
        var stopped = false
        var panelProbe: Task<Void, Never>?
        var panelRevision = 0

        var visiblePanel: SimulatorIntegratedPanel? {
            guard !paused, !stopped, let active, verified || active.integratedIDs.count == 1 else { return nil }
            return active
        }
    }

    let udid: String
    private let initial: SimulatorIntegratedPanel?
    private let streamQueue: DispatchQueue
    private let lock = NSLock()
    private var state = StreamState()
    private let onSurfaceUpdate: @Sendable (IOSurface?, SimulatorIntegratedPanel) -> Void
    private let onFrame: @Sendable () -> Void
    private let onOrientationChange: @Sendable (SimulatorIntegratedPanel) -> Void
    private let onFailure: @Sendable (String) -> Void

    init(
        udid: String,
        initial: SimulatorIntegratedPanel?,
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, SimulatorIntegratedPanel) -> Void,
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
            defer { state.registrations.removeAll(); state.candidates.removeAll() }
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
        // Subscribe while the public display query runs. A cached display
        // can warm its surface, but only updatePanel may publish a route.
        let available = list.compactMap { screen -> (AnyObject, UInt32)? in
            guard let id = Self.screenID(screen), id > 0 else { return nil }
            return (screen, id)
        }
        guard !available.isEmpty else { onFailure("No simulator framebuffer."); return }
        guard lock.withLock({
            guard !state.stopped else { return false }
            for (screen, id) in available { state.candidates[id] = screen }
            return true
        }) else { return }
        refreshPanel(immediate: true)
        for (screen, id) in available where initial?.id == id || initial?.integratedIDs.contains(id) == true {
            registerCallbacks(on: screen, id: id)
        }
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
                guard let self, self.lock.withLock({
                    self.state.visiblePanel?.id == id
                }) else { return }
                self.onFrame()
            },
            { [weak self] unmasked, masked in
                self?.replaceSurface(masked ?? unmasked, id: id)
            },
            { [weak self] _ in self?.refreshPanel() })
        if lock.withLock({ state.stopped }) { unregister(screen, uuid: uuid) }
    }

    private func replaceSurface(_ surface: IOSurface?, id: UInt32) {
        let source = lock.withLock { () -> SimulatorIntegratedPanel? in
            guard !state.stopped else { return nil }
            state.registrations[id]?.surface = surface
            guard let panel = state.visiblePanel, panel.id == id else { return nil }
            return panel
        }
        if let source { onSurfaceUpdate(surface, source) }
    }

    var isFoldable: Bool { (selected?.integratedIDs.count ?? 0) > 1 }
    var confirmedPanel: SimulatorIntegratedPanel? {
        lock.withLock {
            guard state.verified, let panel = state.visiblePanel, state.registrations[panel.id]?.surface != nil
            else { return nil }
            return panel
        }
    }

    private struct Resume {
        let panel: SimulatorIntegratedPanel?
        let surface: IOSurface?
    }

    func setPaused(_ value: Bool) {
        streamQueue.async { [weak self] in
            guard let self else { return }
            let resume = self.lock.withLock { () -> Resume? in
                guard !self.state.stopped, self.state.paused != value else { return nil }
                self.state.paused = value
                self.state.verified = false
                if value {
                    self.state.panelRevision &+= 1
                    self.state.panelProbe?.cancel()
                    return nil
                }
                let panel = self.state.active
                let surface = panel.flatMap { self.state.registrations[$0.id]?.surface }
                return Resume(panel: panel, surface: surface)
            }
            guard let resume else { return }
            if let panel = resume.panel, panel.integratedIDs.count == 1 {
                // A single screen may have lost its surface while paused.
                // Revalidation of the same ID won't send a second update.
                self.onSurfaceUpdate(resume.surface, panel)
            }
            // A single built-in screen cannot change identity on wake. A
            // folded device must recheck the route before publishing again.
            self.refreshPanel(immediate: true)
        }
    }

    var selected: SimulatorIntegratedPanel? { lock.withLock { state.active } }

    // Probe at attach and coalesce changes to display properties. No
    // per-frame commands or idle timer, including on single-screen devices.
    func invalidatePanel() {
        lock.withLock {
            state.verified = false
            state.panelRevision &+= 1
            state.panelProbe?.cancel()
        }
    }

    func refreshPanel(immediate: Bool = false, acknowledgedPose: SimctlManager.PhysicalOrientation? = nil) {
        lock.withLock {
            guard !state.stopped else { return }
            // Only a physical turn of an already verified single screen
            // preserves its digitizer. Live points are surface-local. A
            // properties change, pause or earlier invalidation still wins.
            if let acknowledgedPose, !state.paused, state.verified, state.active?.integratedIDs.count == 1 {
                state.active?.deviceOrientation = acknowledgedPose
            } else {
                state.verified = false
            }
            guard !state.paused else { return }
            state.panelProbe?.cancel()
            state.panelRevision &+= 1
            let revision = state.panelRevision
            state.panelProbe = Task { [weak self, udid] in
                if !immediate { try? await Task.sleep(for: .milliseconds(120)) }
                // After a wake or boot the local screen can be ready well
                // before CoreDevice. Retry without tearing down the layer.
                var confirmed: SimulatorIntegratedPanel?
                for delay in [0, 1, 3] {
                    if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                    guard !Task.isCancelled else { return }
                    confirmed = try? await SimulatorIntegratedPanel.confirmed(udid: udid)
                    if confirmed != nil { break }
                }
                guard !Task.isCancelled, let panel = confirmed else { return }
                self?.streamQueue.async { [weak self] in
                    self?.updatePanel(panel, revision: revision)
                }
            }
        }
    }

    func selectPanel(_ panel: SimulatorIntegratedPanel) {
        streamQueue.async { [weak self] in
            guard let self else { return }
            let revision = self.lock.withLock {
                self.state.panelRevision &+= 1
                self.state.panelProbe?.cancel()
                return self.state.panelRevision
            }
            self.updatePanel(panel, revision: revision)
        }
    }

    private func updatePanel(_ panel: SimulatorIntegratedPanel, revision: Int) {
        let pending = lock.withLock { state.candidates.filter { key, _ in
            (key == panel.id || panel.integratedIDs.contains(key)) && state.registrations[key] == nil
        } }
        for (id, screen) in pending { registerCallbacks(on: screen, id: id) }
        let change = lock.withLock { () -> (changed: Bool, surface: IOSurface?)? in
            // Rotation can supersede the probe during registration. Check
            // the revision and publish the new axes in one critical section.
            guard !state.stopped, !state.paused, state.panelRevision == revision,
                let registration = state.registrations[panel.id] else { return nil }
            // A fold or wake can replace the surface while routing is gated.
            let changed = state.visiblePanel?.id != panel.id && (state.active != nil || registration.surface != nil)
            state.active = panel
            state.verified = true
            return (changed, registration.surface)
        }
        guard let change else {
            if lock.withLock({ !state.stopped && !state.paused && state.panelRevision == revision }) {
                onFailure("Confirmed panel has no framebuffer.")
            }
            return
        }
        SimulatorHIDBridge.shared.setTouchPanel(panel, for: udid)
        if change.changed { onSurfaceUpdate(change.surface, panel) }
        onOrientationChange(panel)
    }
}
