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

/// A slot can be held by the latest frame, a snapshot and several GPU commands.
/// Only the last reader releases it back to the producer.
nonisolated final class AndroidFrameLease: Sendable {
    private let busy: AndroidFrameSlot
    let received: TimeInterval
    let display: AndroidEmulatorMessages.Display
    init(_ slot: AndroidFrameSlot, received: TimeInterval, display: AndroidEmulatorMessages.Display) {
        self.display = display
        busy = slot
        self.received = received
    }
    deinit { busy.release() }
}

nonisolated final class AndroidFrameSlot: Sendable {
    private struct State {
        var busy = false
        var wake: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    func acquire(
        received: TimeInterval = 0, display: AndroidEmulatorMessages.Display = .init()
    ) -> AndroidFrameLease? {
        state.withLock { slot in
            guard !slot.busy else { return nil }
            slot.busy = true
            return AndroidFrameLease(self, received: received, display: display)
        }
    }

    /// Install at most one wakeup per busy slot. A release between the
    /// failed acquire and registration must wake the producer as well.
    func whenAvailable(_ wake: @escaping @Sendable () -> Void) {
        let ready = state.withLock { slot in
            guard slot.busy else { return true }
            slot.wake = wake
            return false
        }
        if ready { wake() }
    }

    fileprivate func release() {
        let wake = state.withLock { slot in
            slot.busy = false
            defer { slot.wake = nil }
            return slot.wake
        }
        wake?()
    }
}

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
    private let serial: String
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
    private struct Frame {
        let received: TimeInterval
        let width: Int
        let height: Int
        let off: Bool
        let display: AndroidEmulatorMessages.Display
    }
    private var pendingFrame: Frame?
    private var generation = 0
    private var longEdge: Int
    private var deliveredFrame = false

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

    /// The emulator resamples before writing to shared memory. Preserve
    /// thin strokes through that pass and the final drawable resampling.
    /// Cap only the extra samples, never the visible Retina pixels.
    static func previewLongEdge(_ edge: CGFloat, displaySize: CGSize, powerSaver: Bool) -> Int {
        let visible = min(8192, max(0, edge.isFinite ? edge : 0))
        // A 1262 px viewport can use the complete 2992 px Pixel panel.
        // Keep the same source during scrolling so text never goes through
        // a second low-resolution subscription just because the UI is fast.
        let budget = powerSaver ? visible : max(visible, min(3072, visible * 2.5))
        return quantizedLongEdge(Int(budget.rounded(.up)), displaySize: displaySize)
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

    static func quantizedLongEdge(_ edge: Int, displaySize: CGSize) -> Int {
        let native = Int(min(8192, max(0, max(displaySize.width, displaySize.height))))
        let stepped = (min(8192, max(edge, 480)) + 127) / 128 * 128
        return native > 0 ? min(stepped, native) : stepped
    }

    static func requestedFrameSize(displaySize: CGSize, longEdge: Int) -> (width: Int, height: Int) {
        let long = max(displaySize.width, displaySize.height)
        guard long.isFinite, long > 0, displaySize.width > 0, displaySize.height > 0 else {
            return (longEdge, longEdge)
        }
        let scale = min(1, CGFloat(longEdge) / long)
        return (
            max(1, Int((displaySize.width * scale).rounded())),
            max(1, Int((displaySize.height * scale).rounded())))
    }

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
        var resize = false
        let changed = lock.withLock {
            guard !stopped, self.generation == generation else { return false }
            statistics.record(frame, generation: generation)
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
        let off = frame.width == 0 || frame.height == 0
        let width = off ? requested.width : frame.width
        let height = off ? requested.height : frame.height
        deliver(Frame(received: received, width: width, height: height, off: off, display: frame.display),
                generation: generation)
    }
}

nonisolated extension AndroidScreenStream {
    private struct Delivery {
        let surface: IOSurface
        let lease: AndroidFrameLease
        let mapping: FrameMapping
        let frame: Frame
    }

    /// The emulator only reports changes. If all surfaces are busy when
    /// scrolling stops, deliver the last update as soon as a reader leaves.
    private func deliver(_ incoming: Frame?, generation: Int) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        let result: Delivery? = lock.withLock {
            guard !stopped, self.generation == generation, let mapping,
                let frame = incoming ?? pendingFrame else { return nil }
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

    /// Copies the emulator's RGBA rows into an RGBA surface. The screenshot
    /// API has no BGRA format, so a channel swap would be a second CPU pass.
    /// `nil` paints black.
    static func fill(_ surface: IOSurface, from rgba: UnsafeRawPointer?, width: Int, height: Int) {
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let destination = surface.baseAddress
        let destinationStride = surface.bytesPerRow
        let sourceStride = width * 4
        var target = vImage_Buffer(data: destination, height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: destinationStride)
        guard let rgba else {
            let black: [UInt8] = [0, 0, 0, 255]
            vImageBufferFill_ARGB8888(&target, black, vImage_Flags(kvImageNoFlags))
            return
        }
        if sourceStride == destinationStride {
            memcpy(destination, rgba, sourceStride * height)
            return
        }
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: rgba), height: target.height,
                                   width: target.width, rowBytes: sourceStride)
        vImageCopyBuffer(&source, &target, 4, vImage_Flags(kvImageNoFlags))
    }

    /// The shared file the emulator writes frames into, private to this user.
    private final class FrameMapping: @unchecked Sendable {
        // Mutated under deliveryLock. Completion handlers retain this mapping
        // through a resize, suspend or stop.
        var blitter: AndroidFrameBlitter?
        let allocationSize: Int
        let base: UnsafeMutableRawPointer
        let length: Int
        let url: URL
        private let directory: String

        init?(length: Int) {
            // The prefix lets `SimulatorTempStorage.pruneAbandoned` remove a
            // directory a crash leaves behind.
            let template = (NSTemporaryDirectory() as NSString).appendingPathComponent(
                "\(SimulatorTempStorage.directoryPrefix)\(getpid()).XXXXXX")
            var buffer = Array(template.utf8CString)
            guard length > 0, let made = mkdtemp(&buffer) else { return nil }
            let directory = String(cString: made)
            let url = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("frame")
            let page = Int(getpagesize())
            let allocation = (length + page - 1) / page * page
            let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            var mapped: UnsafeMutableRawPointer?
            if descriptor >= 0 {
                if ftruncate(descriptor, off_t(allocation)) == 0 {
                    mapped = mmap(nil, allocation, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
                }
                Darwin.close(descriptor)
            }
            guard let mapped, mapped != MAP_FAILED else {
                try? FileManager.default.removeItem(atPath: directory)
                return nil
            }
            self.allocationSize = allocation
            self.blitter = AndroidFrameBlitter(base: mapped, allocation: allocation)
            self.base = mapped
            self.length = length
            self.url = url
            self.directory = directory
        }

        deinit {
            blitter = nil
            munmap(base, allocationSize)
            try? FileManager.default.removeItem(atPath: directory)
        }
    }
}
