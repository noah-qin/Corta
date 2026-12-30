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

nonisolated extension AndroidScreenStream {
    struct Frame {
        let received: TimeInterval
        let width: Int
        let height: Int
        let off: Bool
        let display: AndroidEmulatorMessages.Display
    }

    struct Delivery {
        let surface: IOSurface
        let lease: AndroidFrameLease
        let mapping: FrameMapping
        let frame: Frame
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
    final class FrameMapping: @unchecked Sendable {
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

/// A display reconfiguration can briefly report an empty surface. Hold the
/// last good frame for one bounded interval. Repeated empty frames must not
/// keep a genuinely powered-off display visible indefinitely.
nonisolated struct AndroidDisplayPower {
    enum Decision: Equatable { case publish, wait(UInt64), ignore }
    private var sequence: UInt64 = 0
    private var waiting: UInt64?
    private var showingImage = false

    mutating func receive(empty: Bool) -> Decision {
        if !empty {
            showingImage = true
            waiting = nil
            return .publish
        }
        guard showingImage else { return .publish }
        guard waiting == nil else { return .ignore }
        sequence &+= 1
        waiting = sequence
        return .wait(sequence)
    }

    mutating func confirm(_ ticket: UInt64) -> Bool {
        guard waiting == ticket else { return false }
        waiting = nil
        showingImage = false
        return true
    }

    mutating func resubscribe() {
        waiting = nil
    }
}
