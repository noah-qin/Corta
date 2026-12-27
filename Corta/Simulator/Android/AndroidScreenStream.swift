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
import os
import Synchronization

/// A slot can be held by the latest frame, a snapshot and several GPU commands.
/// Only the last reader releases it back to the producer.
nonisolated final class AndroidFrameLease: Sendable {
    private let busy: AndroidFrameSlot
    init(_ slot: AndroidFrameSlot) { busy = slot }
    deinit { busy.release() }
}

nonisolated final class AndroidFrameSlot: Sendable {
    private struct State {
        var busy = false
        var wake: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    func acquire() -> AndroidFrameLease? {
        state.withLock { slot in
            guard !slot.busy else { return nil }
            slot.busy = true
            return AndroidFrameLease(self)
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
/// Frames are in the panel's natural orientation, the space touches use.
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
    private var connection: AndroidGRPCConnection?
    private var call: UInt32?
    private var mapping: FrameMapping?
    private var surfaces: [IOSurface] = []
    private var slots: [AndroidFrameSlot] = []
    private let deliveryLock = NSLock()
    private struct Frame {
        let width: Int
        let height: Int
        let off: Bool
    }
    private var pendingFrame: Frame?
    private var resizeGeneration = 0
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
    }

    deinit {
        connection?.close()
    }

    func start() {
        queue.async { self.open() }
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
        let budget = powerSaver ? visible : max(visible, min(2048, visible * 1.6))
        return quantizedLongEdge(Int(budget.rounded(.up)), displaySize: displaySize)
    }

    func setDisplayPixelSize(_ size: CGSize) {
        let edge = max(size.width, size.height)
        guard edge.isFinite, edge > 0 else { return }
        let wanted = Self.previewLongEdge(edge, displaySize: displaySize, powerSaver: powerSaver)
        queue.async { [weak self] in
            guard let self else { return }
            self.resizeGeneration &+= 1
            let revision = self.resizeGeneration
            guard self.lock.withLock({
                guard !self.stopped, self.longEdge != wanted else { return false }
                guard self.connection != nil else { self.longEdge = wanted; return false }
                return true
            }) else { return }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
                guard let self, self.resizeGeneration == revision,
                    self.lock.withLock({ !self.stopped }) else { return }
                self.longEdge = wanted
                self.subscribe()
            }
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
        let changed = lock.withLock {
            defer { lastPosture = next }
            return lastPosture != nil && lastPosture != next
        }
        posture(next)
        guard changed else { return }
        // Some foldables stop publishing the former panel without an end
        // marker. Subscribe again after Android has activated the new panel.
        queue.asyncAfter(deadline: .now() + .milliseconds(700)) { [weak self] in
            guard let self, self.lock.withLock({ !self.stopped && self.lastPosture == next }) else { return }
            self.subscribe()
        }
    }

    var metrics: AndroidStreamStatistics { lock.withLock { statistics } }

    private func subscribe() {
        let (connection, previousCall, edge) = lock.withLock { (self.connection, call, longEdge) }
        guard let connection else { return }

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
        deliver(Frame(width: width, height: height, off: off), generation: generation)
    }
}

nonisolated extension AndroidScreenStream {
    /// The emulator only reports changes. If all surfaces are busy when
    /// scrolling stops, deliver the last update as soon as a reader leaves.
    private func deliver(_ incoming: Frame?, generation: Int) {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        let result: (IOSurface, AndroidFrameLease)? = lock.withLock {
            guard !stopped, self.generation == generation, let mapping,
                let frame = incoming ?? pendingFrame else { return nil }
            let width = frame.width
            let height = frame.height
            guard (1...8192).contains(width), (1...8192).contains(height), width * height * 4 <= mapping.length
            else { return nil }
            guard let (target, lease) = nextSurface(width: width, height: height) else {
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
            Self.fill(target, from: frame.off ? nil : mapping.base, width: width, height: height)
            deliveredFrame = true
            return (target, lease)
        }
        guard let (surface, lease) = result else { return }
        onSurfaceUpdate(surface, lease)
    }

    /// Three surfaces in rotation, so the one the GPU is sampling is not the
    /// one being written.
    private func nextSurface(width: Int, height: Int) -> (IOSurface, AndroidFrameLease)? {
        if let first = surfaces.first, first.width != width || first.height != height {
            surfaces = []
            slots = []
        }
        for index in slots.indices {
            if let lease = slots[index].acquire() { return (surfaces[index], lease) }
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
            return slot.acquire().map { (surface, $0) }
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
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: rgba), height: target.height,
                                   width: target.width, rowBytes: sourceStride)
        vImageCopyBuffer(&source, &target, 4, vImage_Flags(kvImageNoFlags))
    }

    /// The shared file the emulator writes frames into, private to this user.
    private final class FrameMapping {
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
            let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            var mapped: UnsafeMutableRawPointer?
            if descriptor >= 0 {
                if ftruncate(descriptor, off_t(length)) == 0 {
                    mapped = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0)
                }
                Darwin.close(descriptor)
            }
            guard let mapped, mapped != MAP_FAILED else {
                try? FileManager.default.removeItem(atPath: directory)
                return nil
            }
            self.base = mapped
            self.length = length
            self.url = url
            self.directory = directory
        }

        deinit {
            munmap(base, length)
            try? FileManager.default.removeItem(atPath: directory)
        }
    }
}
