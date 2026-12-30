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

import Accelerate
import CoreVideo
import Darwin
import Foundation
import IOSurface
import Metal
import os
import Synchronization

/// Live Android screen from the emulator's gRPC `streamScreenshot`: the
/// emulator renders on the host and writes each changed frame into a mapped
/// file, so nothing is encoded in the guest and a still screen costs nothing.
///
/// The delivered image is already rotated. Keep its display metadata
/// with the same frame until the transfer completes.
nonisolated final class AndroidScreenStream: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-stream")
    private static let firstFrameTimeout = DispatchTimeInterval.seconds(10)

    let udid: String
    let serial: String
    private let displaySize: CGSize
    private let powerSaver: Bool
    private let modeSizes: [AndroidEmulatorMessages.Mode: CGSize]
    private let metadata: @Sendable (AndroidEmulatorMessages.Display) -> Void
    private let posture: @Sendable (AndroidEmulatorMessages.Posture) -> Void
    private var lastPosture: AndroidEmulatorMessages.Posture?
    private var lastDisplay: AndroidEmulatorMessages.Display?
    private var statistics = AndroidStreamStatistics()
    private let endpointProvider: @Sendable (String) -> AndroidEmulatorEndpoint?
    private let onSurfaceUpdate: @Sendable (IOSurface?, AndroidFrameLease) -> Void
    private let onFailure: @Sendable (String) -> Void

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var stopped = false
    private var paused = false
    private var suspended = false
    private var refreshTicket = 0
    private var visibleEdge: CGFloat = 0
    private var pendingEdge: Int?
    private var thermalObserver: NSObjectProtocol?
    private var connection: AndroidGRPCConnection?
    private var call: UInt32?
    private var mapping: FrameMapping?
    private var surfaces: [IOSurface] = []
    private var slots: [AndroidFrameSlot] = []
    private let deliveryLock = NSLock()
    private var nextDelivery = 0
    private var published = 0
    private var pendingFrame: Frame?
    private var generation = 0
    private var longEdge: Int
    private var deliveredFrame = false
    private var power = AndroidDisplayPower()

    init(
        udid: String,
        serial: String,
        displaySize: CGSize,
        longEdge: Int = 1600,
        powerSaver: Bool = false,
        modeSizes: [AndroidEmulatorMessages.Mode: CGSize] = [:],
        endpointProvider: @escaping @Sendable (String) -> AndroidEmulatorEndpoint? = {
            AndroidEmulatorDiscovery.endpoint(forSerial: $0)
        },
        metadata: @escaping @Sendable (AndroidEmulatorMessages.Display) -> Void = { _ in },
        posture: @escaping @Sendable (AndroidEmulatorMessages.Posture) -> Void = { _ in },
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, AndroidFrameLease) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.udid = udid
        self.serial = serial
        self.displaySize = displaySize
        self.powerSaver = powerSaver
        self.modeSizes = modeSizes
        self.longEdge = Self.quantizedLongEdge(longEdge, displaySize: displaySize)
        self.endpointProvider = endpointProvider
        self.metadata = metadata
        self.posture = posture
        self.onSurfaceUpdate = onSurfaceUpdate
        self.onFailure = onFailure
        self.queue = DispatchQueue(
            label: "dev.noahqin.Corta.android-stream.\(serial)", qos: .userInteractive)
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.queue.async { [weak self] in self?.updateResolution() }
        }
    }

    deinit {
        if let thermalObserver { NotificationCenter.default.removeObserver(thermalObserver) }
        connection?.close()
    }

    func start() {
        queue.async { self.open() }
    }

    func setPaused(_ value: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let resume = self.lock.withLock {
                self.paused = value
                let restart = self.suspended && !value
                if restart { self.suspended = false }
                return (restart, self.generation)
            }
            if resume.0 { self.subscribe() } else if !value { self.deliver(nil, generation: resume.1) }
        }
    }

    func suspendFrames() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard !self.stopped, self.paused, !self.suspended else { return }
                self.suspended = true
                self.generation &+= 1
                if let call = self.call { self.connection?.cancel(call) }
                self.call = nil
                self.mapping = nil
                self.surfaces = []
                self.slots = []
                self.pendingFrame = nil
            }
        }
    }

    func stop() {
        let closing = lock.withLock { () -> AndroidGRPCConnection? in
            stopped = true
            generation += 1
            mapping = nil
            pendingFrame = nil
            surfaces = []
            slots = []
            call = nil
            defer { connection = nil }
            return connection
        }
        closing?.close()
        if closing != nil, DiagnosticsEnvironment.simulatorMetrics() {
            let summary = metrics
            Self.logger.notice(
                "received=\(summary.received) sourceGaps=\(summary.skipped) timestampUs=\(summary.timestampUs)"
            )
        }
    }

    func setDisplayPixelSize(_ size: CGSize) {
        let edge = max(size.width, size.height)
        guard edge.isFinite, edge > 0 else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.visibleEdge = edge
            self.updateResolution()
        }
    }

    // Confined to queue. Coalesce equivalent layout passes without
    // postponing a pending higher resolution indefinitely.
    private func updateResolution() {
        guard visibleEdge > 0 else { return }
        let constrained = powerSaver || ProcessInfo.processInfo.thermalState.rawValue >= 2
        let wanted = Self.previewLongEdge(visibleEdge, displaySize: displaySize, powerSaver: constrained)
        guard pendingEdge != wanted else { return }
        pendingEdge = nil
        guard lock.withLock({
            guard !stopped, longEdge != wanted else { return false }
            guard connection != nil else { longEdge = wanted; return false }
            return true
        }) else { return }
        pendingEdge = wanted
        queue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
            guard let self, self.pendingEdge == wanted else { return }
            self.subscribe()
        }
    }
}

nonisolated extension AndroidScreenStream {
    private func open() {
        guard lock.withLock({ !stopped }) else { return }
        guard let endpoint = endpointProvider(serial),
            let opened = AndroidGRPCConnection(endpoint: endpoint)
        else {
            onFailure("The emulator's control service was not found.")
            return
        }
        let accepted = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            connection = opened
            return true
        }
        guard accepted else {
            opened.close()
            return
        }
        opened.call(method: "streamNotification", message: [], onMessage: { [weak self] notification in
            if let data = AndroidEmulatorMessages.nested(4, in: notification),
                let state = AndroidEmulatorMessages.posture(data) {
                self?.panelChanged(state)
            }
        }, onClose: { _ in })
        subscribe()
    }

    private func panelChanged(_ next: AndroidEmulatorMessages.Posture) {
        let (changed, ticket) = lock.withLock {
            defer { lastPosture = next }
            let changed = lastPosture != nil && lastPosture != next
            if changed { refreshTicket &+= 1 }
            return (changed, refreshTicket)
        }
        posture(next)
        guard changed else { return }
        // Some foldables stop publishing the former panel without an end
        // marker. Subscribe again after Android has activated the new panel.
        queue.asyncAfter(deadline: .now() + .milliseconds(700)) { [weak self] in
            guard let self, self.lock.withLock({
                !self.stopped && self.lastPosture == next && self.refreshTicket == ticket
            }) else { return }
            self.subscribe()
        }
    }

    var metrics: AndroidStreamStatistics { lock.withLock { statistics } }

    private func subscribe() {
        let (connection, previousCall, edge) = lock.withLock {
            if let pendingEdge { longEdge = pendingEdge; self.pendingEdge = nil }
            return (self.connection, call, longEdge)
        }
        guard let connection, lock.withLock({ !suspended && !stopped }) else { return }
        let panel = lock.withLock { () -> CGSize in
            let size = lastDisplay?.folded?.size ?? lastDisplay?.modeSize ?? displaySize
            if lastDisplay?.orientation?.isLandscape == true { return CGSize(width: size.height, height: size.width) }
            return size
        }
        let size = Self.requestedFrameSize(displaySize: panel, longEdge: edge)
        guard size.width * size.height <= 16_777_216,
              let next = FrameMapping(length: size.width * size.height * 4) else {
            fail("Could not create the frame buffer.")
            return
        }
        guard let current = lock.withLock({ () -> Int? in
            guard !stopped else { return nil }
            deliveredFrame = false
            power.resubscribe()
            refreshTicket &+= 1
            generation += 1
            pendingFrame = nil
            mapping = next
            return generation
        }) else { return }
        queue.asyncAfter(deadline: .now() + Self.firstFrameTimeout) { [weak self] in
            guard let self,
                  self.lock.withLock({ !self.stopped && !self.deliveredFrame && self.generation == current }) else {
                return
            }
            self.fail("The emulator sent no frame.")
        }
        SimulatorFrameTrace.event(
                "subscribe \(ProcessInfo.processInfo.systemUptime) \(current) \(size.width) \(size.height)")
        if let previousCall { connection.cancel(previousCall) }
        let started = connection.call(
            method: "streamScreenshot",
            message: AndroidEmulatorMessages.imageFormat(
                width: size.width, height: size.height, mmapURL: next.url.absoluteString),
            onMessage: { [weak self] message in
                self?.receive(message, generation: current, requested: size)
            },
            onClose: { [weak self] _ in
                guard let self, self.lock.withLock({ self.generation == current }) else { return }
                self.fail("The emulator ended the screen stream.")
            })
        lock.withLock { if generation == current { call = started } }
    }

    private func fail(_ reason: String) {
        guard lock.withLock({ !stopped }) else { return }
        stop()
        Self.logger.error("Android stream for \(self.serial, privacy: .public): \(reason, privacy: .public)")
        onFailure(reason)
    }

    private func receive(
        _ message: ArraySlice<UInt8>, generation: Int, requested: (width: Int, height: Int)
    ) {
        guard var incoming = AndroidEmulatorMessages.frame(from: message) else { return }
        let received = SimulatorFrameTrace.enabled ? ProcessInfo.processInfo.systemUptime : 0
        SimulatorFrameTrace.event("receive \(received) \(generation) \(incoming.sequence)")
        incoming.display.resolveMode(using: modeSizes)
        let frame = incoming
        let off = frame.width == 0 || frame.height == 0
        let decision = lock.withLock { () -> AndroidDisplayPower.Decision in
            guard !stopped, self.generation == generation else { return .ignore }
            statistics.record(frame, generation: generation)
            return power.receive(empty: off)
        }
        switch decision {
        case .ignore: return
        case .wait(let ticket):
            let blank = Frame(received: received, width: requested.width, height: requested.height,
                              off: true, display: lock.withLock { lastDisplay } ?? frame.display)
            queue.asyncAfter(deadline: .now() + .milliseconds(140)) { [weak self] in
                self?.deliver(blank, generation: generation, powerTicket: ticket)
            }
            return
        case .publish: break
        }
        var resize = false
        let changed = lock.withLock {
            guard !stopped, self.generation == generation else { return false }
            guard frame.display != lastDisplay else { return false }
            resize = (lastDisplay?.orientation?.isLandscape ?? false)
                != (frame.display.orientation?.isLandscape ?? false)
                || lastDisplay?.folded?.size != frame.display.folded?.size
                || (lastDisplay?.modeSize ?? displaySize) != (frame.display.modeSize ?? displaySize)
            if resize { refreshTicket &+= 1 }
            lastDisplay = frame.display
            return true
        }
        if changed { metadata(frame.display) }
        if resize {
            queue.asyncAfter(deadline: .now() + .milliseconds(160)) { [weak self] in
                guard let self, self.lock.withLock({
                    !self.stopped && self.generation == generation && self.lastDisplay == frame.display
                }) else { return }
                self.subscribe()
            }
        }
        let width = off ? requested.width : frame.width
        let height = off ? requested.height : frame.height
        deliver(Frame(received: received, width: width, height: height, off: off, display: frame.display),
                generation: generation)
    }
}

nonisolated extension AndroidScreenStream {

    /// The emulator only reports changes. If all surfaces are busy when
    /// scrolling stops, deliver the last update as soon as a reader leaves.
    private func deliver(_ incoming: Frame?, generation: Int, powerTicket: UInt64? = nil) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        let result: Delivery? = lock.withLock {
            guard !stopped, self.generation == generation, let mapping,
                let frame = incoming ?? pendingFrame else { return nil }
            if let powerTicket, !power.confirm(powerTicket) { return nil }
            let width = frame.width
            let height = frame.height
            guard (1...8192).contains(width), (1...8192).contains(height), width * height * 4 <= mapping.length
            else { return nil }
            if paused { pendingFrame = frame; deliveredFrame = true; return nil }
            guard let (target, lease) = nextSurface(for: frame) else {
                guard slots.count == 3 else { return nil }
                pendingFrame = frame
                for slot in slots {
                    slot.whenAvailable { [weak self] in
                        self?.queue.async { [weak self] in self?.deliver(nil, generation: generation) }
                    }
                }
                return nil
            }
            pendingFrame = nil
            deliveredFrame = true
            return Delivery(surface: target, lease: lease, mapping: mapping, frame: frame)
        }
        guard let result else { return }
        dispatch(result, generation: generation)
    }

    private func dispatch(_ delivery: Delivery, generation: Int) {
        let surface = delivery.surface, lease = delivery.lease
        let mapping = delivery.mapping, frame = delivery.frame
        nextDelivery &+= 1
        let ticket = nextDelivery
        if !frame.off, let blitter = mapping.blitter,
           let buffer = blitter.copy(into: surface) {
            // QEMU owns the source and can overwrite it. Always publish a
            // leased snapshot, never bind the live mmap as a display texture.
            buffer.addCompletedHandler { [weak self, mapping, lease] command in
                guard let self else { return }
                self.deliveryLock.lock()
                defer { self.deliveryLock.unlock() }
                guard ticket > self.published, self.lock.withLock({
                    guard !self.stopped, generation == self.generation else { return false }
                    if self.paused { self.pendingFrame = frame; return false }
                    return true
                }) else { return }
                if command.status != .completed {
                    mapping.blitter = nil
                    Self.fill(surface, from: mapping.base, width: frame.width, height: frame.height)
                }
                self.published = ticket
                SimulatorFrameTrace.event("blit \(command.gpuStartTime) \(command.gpuEndTime)")
                self.onSurfaceUpdate(surface, lease)
            }
            buffer.commit()
            return
        }
        Self.fill(surface, from: frame.off ? nil : mapping.base, width: frame.width, height: frame.height)
        guard lock.withLock({ !stopped && self.generation == generation && !paused }) else { return }
        published = ticket
        onSurfaceUpdate(surface, lease)
    }

    /// Three surfaces in rotation, so the one the GPU is sampling is not the
    /// one being written.
    private func nextSurface(for frame: Frame) -> (IOSurface, AndroidFrameLease)? {
        let width = frame.width, height = frame.height
        if let first = surfaces.first, first.width != width || first.height != height {
            surfaces = []
            slots = []
        }
        for index in slots.indices {
            if let lease = slots[index].acquire(received: frame.received, display: frame.display) {
                return (surfaces[index], lease)
            }
        }
        if surfaces.count < 3 {
            let properties: [IOSurfacePropertyKey: any Sendable] = [
                .width: width, .height: height, .bytesPerElement: 4,
                .pixelFormat: kCVPixelFormatType_32RGBA,
            ]
            guard let surface = IOSurface(properties: properties) else { return nil }
            surfaces.append(surface)
            let slot = AndroidFrameSlot()
            slots.append(slot)
            return slot.acquire(received: frame.received, display: frame.display).map { (surface, $0) }
        }
        return nil
    }
}
