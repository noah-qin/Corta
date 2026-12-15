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

import CortaTerminal
import Foundation
import Metal
import Synchronization
import Testing

@testable import Corta

/// Image decoding lives off the frame path. The frame path
/// (`texture(for:)`, `draw`) is a pure cache lookup; `update(table:...)`
/// only *schedules* decodes onto an injected scheduler; reused image ids
/// invalidate the texture decoded from the old bytes; and pruning runs even
/// when the last placement disappears.
@MainActor
@Suite("Image decode pipeline", .serialized, .metalSerialized)
struct ImageDecodePipelineTests {
    @Test("a slow GPU upload cannot block the frame's cache lookups")
    func cacheLookupDoesNotWaitForUpload() throws {
        let device = try #require(Self.makeDevice())
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let renderer = KittyImageRenderer(
            device: device,
            makeTexture: { descriptor in
                entered.signal()
                release.wait()
                return device.makeTexture(descriptor: descriptor)
            })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 255)
        let id = KittyGraphics.ImageID(rawValue: 1)
        let data = try #require(Self.table(of: terminal).image(id))
        // The test waits synchronously; its worker must not queue behind
        // other tests occupying the shared executor's worker threads.
        let upload = Thread {
            _ = renderer.texture(for: id, data: data)
            finished.signal()
        }
        upload.qualityOfService = .userInitiated
        upload.start()
        let enteredResult = entered.wait(timeout: .now() + .seconds(5 * testTimeoutScale))
        try #require(enteredResult == .success)
        let lookedUp = DispatchSemaphore(value: 0)
        let observation = Mutex<(missing: Bool, milliseconds: Double)?>(nil)
        let lookup = Thread {
            let start = DispatchTime.now().uptimeNanoseconds
            let missing = renderer.texture(for: id) == nil
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            observation.withLock { $0 = (missing, milliseconds) }
            lookedUp.signal()
        }
        lookup.qualityOfService = .userInitiated
        lookup.start()
        // A real cache-lock regression must fail within a ceiling, then
        // release the upload; it must not hang or let a timed gate mask it.
        let lookupResult = lookedUp.wait(timeout: .now() + .seconds(5 * testTimeoutScale))
        release.signal()
        #expect(finished.wait(timeout: .now() + .seconds(5 * testTimeoutScale)) == .success)
        try #require(lookupResult == .success)
        let result = try #require(observation.withLock { $0 })
        #expect(result.missing)
        #expect(result.milliseconds < 100)
        #expect(renderer.texture(for: id) != nil)
    }

    @Test("replacements and deletions do not orphan queued jobs")
    func replacementBacklogIsBoundedAndCoalesced() throws {
        let device = try #require(Self.makeDevice())
        let count = Counter()
        var work: [@Sendable () -> Void] = []
        let renderer = Self.makeRenderer(device: device, decodeCount: count) { work.append($0) }
        var terminal = Terminal(rows: 10, columns: 40)
        func update() {
            renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        }
        for byte in UInt8(0)..<100 {
            Self.placeRGBA(&terminal, id: 1, byte: byte)
            update()
        }
        #expect(work.count == 1)
        work.removeFirst()()
        #expect(count.value == 0, "superseded bytes must not decode")
        update()
        #expect(work.count == 1)
        work.removeFirst()()
        #expect(count.value == 1)
        #expect(renderer.textureCount == 1)

        Self.placeRGBA(&terminal, id: 2, byte: 0)
        update()
        terminal.feed(Array("\u{1B}_Ga=d,d=i,i=2\u{1B}\\".utf8))
        update()
        work.removeFirst()()
        #expect(count.value == 1, "deleted queued image must not decode")
    }

    @Test("visible images over the pane budget wait instead of evicting each other every frame")
    func visibleOverflowDoesNotThrash() throws {
        let device = try #require(Self.makeDevice())
        let decodes = Counter()
        // 2×2 bgra = 16 bytes: the budget holds one of the two visible images.
        let renderer = KittyImageRenderer(
            device: device, textureByteBudget: 16,
            decodeImage: { data in
                decodes.value += 1
                return KittyImageRenderer.decode(data)
            },
            decodeScheduler: { $0() })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 1)
        Self.placeRGBA(&terminal, id: 2, byte: 2)
        func update() {
            renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        }
        for _ in 0..<10 { update() }
        // Evicting a visible image to install the other re-decoded it on the
        // next frame, without end.
        #expect(decodes.value == 2, "each image decodes once; the overflow waits")
        #expect(renderer.textureCount == 1)

        // Room appears when the shown image goes: the waiting one installs.
        let shown: UInt32 = renderer.texture(for: KittyGraphics.ImageID(rawValue: 1)) != nil ? 1 : 2
        terminal.feed(Array("\u{1B}_Ga=d,d=i,i=\(shown)\u{1B}\\".utf8))
        update()
        update()
        #expect(renderer.texture(for: KittyGraphics.ImageID(rawValue: 3 - shown)) != nil)
        #expect(decodes.value == 3)
    }

    @Test("actual scheduled jobs are bounded across panes")
    func globalDecodeAdmissionIsBounded() throws {
        let device = try #require(Self.makeDevice())
        var work: [@Sendable () -> Void] = []
        let a = Self.makeRenderer(device: device, decodeCount: Counter()) { work.append($0) }
        let b = Self.makeRenderer(device: device, decodeCount: Counter()) { work.append($0) }
        var terminal = Terminal(rows: 10, columns: 40)
        for id in UInt32(1)...8 { Self.placeRGBA(&terminal, id: id, byte: 255) }
        for renderer in [a, b] {
            renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        }
        #expect(work.count == 2)
        while !work.isEmpty { work.removeFirst()() }
        b.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(work.count == 2, "another pane retries after admission is released")
        while !work.isEmpty { work.removeFirst()() }
    }
}

// MARK: - Fixtures

extension ImageDecodePipelineTests {
    private static func makeDevice() -> MTLDevice? { MTLCreateSystemDefaultDevice() }

    /// Escaping closures mutate counters, so they need a reference — with a
    /// synchronous/captured scheduler nothing here actually races.
    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    /// Transmits *and places* (`a=T`) a 2×2 RGBA image at the cursor, like
    /// `icat` does, and returns the terminal whose grid holds the table.
    private static func placeRGBA(
        _ terminal: inout Terminal, id: UInt32, byte: UInt8, control: String = ""
    ) {
        let payload = [UInt8](repeating: byte, count: 2 * 2 * 4)
        let suffix = control.isEmpty ? "" : ",\(control)"
        let command = "\u{1B}_Ga=T,i=\(id),f=32,s=2,v=2\(suffix);\(Data(payload).base64EncodedString())\u{1B}\\"
        terminal.feed(Array(command.utf8))
    }

    private static func table(of terminal: Terminal) -> ImagePlacementTable {
        terminal.grid.imagePlacements
    }

    private static func makeRenderer(
        device: MTLDevice,
        decodeCount: Counter,
        scheduled: @escaping (@escaping @Sendable () -> Void) -> Void
    ) -> KittyImageRenderer {
        KittyImageRenderer(
            device: device,
            decodeImage: { data in
                decodeCount.value += 1
                return KittyImageRenderer.decode(data)
            },
            decodeScheduler: scheduled)
    }

    /// Ten rows of 10×20-point cells.
    private static func viewport(offset: Int = 0, scrollbackTotalPushed: Int = 0) -> KittyImageRenderer.ImageViewport {
        .init(rows: 10, offset: offset, scrollbackTotalPushed: scrollbackTotalPushed, cellWidth: 10, cellHeight: 20)
    }
}

// MARK: - Scheduling and cache lifetime

extension ImageDecodePipelineTests {
    @Test("the frame path never decodes: update schedules, lookups only read")
    func framePathNeverDecodes() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let decodeCount = Counter()
        var work: [@Sendable () -> Void] = []
        let renderer = Self.makeRenderer(device: device, decodeCount: decodeCount) { work.append($0) }
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 0xFF)
        let id = KittyGraphics.ImageID(rawValue: 1)

        // One update: the decode is scheduled, not performed, and a
        // frame-path lookup finds nothing yet — without decoding anything.
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(work.count == 1)
        #expect(decodeCount.value == 0)
        #expect(renderer.texture(for: id) == nil)
        #expect(decodeCount.value == 0, "a frame-path lookup must never decode")

        // The scheduled work runs (off the frame path in production):
        // exactly one decode, then the texture exists.
        for item in work { item() }
        #expect(decodeCount.value == 1)
        #expect(renderer.texture(for: id) != nil)

        // Later frames are pure cache hits: no reschedule, no re-decode.
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(work.count == 1)
        #expect(renderer.texture(for: id) != nil)
        #expect(decodeCount.value == 1)
    }

    @Test("a reused image id invalidates the texture decoded from the old bytes")
    func reusedImageIDInvalidatesOldTexture() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let decodeCount = Counter()
        let renderer = Self.makeRenderer(device: device, decodeCount: decodeCount) { $0() }
        var terminal = Terminal(rows: 10, columns: 40)
        let id = KittyGraphics.ImageID(rawValue: 1)

        Self.placeRGBA(&terminal, id: 1, byte: 0xFF)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        let first = try #require(renderer.texture(for: id))
        #expect(decodeCount.value == 1)

        // Same id, new transmission: the placement table's generation moved,
        // so the cached texture is stale and the image re-decodes once.
        Self.placeRGBA(&terminal, id: 1, byte: 0x7F)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        let second = try #require(renderer.texture(for: id))
        #expect(decodeCount.value == 2)
        #expect(first !== second)
    }

    @Test("a re-transmission keeps the previous texture until the new one is installed")
    func retransmissionKeepsThePreviousTexture() throws {
        let device = try #require(Self.makeDevice())
        let hold = Mutex(false)
        let queued = Mutex<[@Sendable () -> Void]>([])
        let renderer = Self.makeRenderer(device: device, decodeCount: Counter()) { job in
            if hold.withLock({ $0 }) {
                queued.withLock { $0.append(job) }
            } else {
                job()
            }
        }
        var terminal = Terminal(rows: 10, columns: 40)
        let id = KittyGraphics.ImageID(rawValue: 1)
        Self.placeRGBA(&terminal, id: 1, byte: 0x10)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        let first = try #require(renderer.texture(for: id))

        hold.withLock { $0 = true }
        Self.placeRGBA(&terminal, id: 1, byte: 0xE0)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(queued.withLock { $0.count } == 1)
        #expect(renderer.texture(for: id) === first, "the old frame stays until the new decode is installed")
        queued.withLock { $0.removeFirst() }()
        let second = try #require(renderer.texture(for: id))
        #expect(second !== first)
    }

    @Test("a full pane keeps the previous texture until the replacement is installed")
    func fullBudgetReplacementDoesNotBlank() throws {
        let device = try #require(Self.makeDevice())
        final class Seen: @unchecked Sendable {
            var renderer: KittyImageRenderer?
            var duringUpload: MTLTexture?
        }
        let seen = Seen()
        let id = KittyGraphics.ImageID(rawValue: 1)
        let renderer = KittyImageRenderer(
            device: device, textureByteBudget: 16,
            decodeScheduler: { $0() },
            makeTexture: { descriptor in
                seen.duringUpload = seen.renderer?.texture(for: id)
                return device.makeTexture(descriptor: descriptor)
            })
        seen.renderer = renderer
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 0x10)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        let first = try #require(renderer.texture(for: id))
        #expect(renderer.cachedTextureBytes == 16)

        seen.duringUpload = nil
        Self.placeRGBA(&terminal, id: 1, byte: 0xE0)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(seen.duringUpload === first, "the old frame stays through the upload")
        let second = try #require(renderer.texture(for: id))
        #expect(second !== first)
        #expect(renderer.cachedTextureBytes == 16)
    }

    @Test("closing a pane releases an in-flight decode permit")
    func retiredPaneReleasesAnInFlightDecodePermit() throws {
        let device = try #require(Self.makeDevice())
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let baseline = KittyImageRenderer.decodeBudget.reservedBytes
        var renderer: KittyImageRenderer? = KittyImageRenderer(
            device: device,
            decodeImage: { _ in
                started.signal()
                release.wait()
                return nil
            },
            decodeScheduler: { DispatchQueue.global(qos: .userInitiated).async(execute: $0) })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 1)
        renderer?.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(started.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(KittyImageRenderer.decodeBudget.reservedBytes == baseline + 1)
        renderer = nil
        #expect(
            KittyImageRenderer.decodeBudget.reservedBytes == baseline + 1,
            "closing the pane does not drop the permit before the decode returns")
        release.signal()
        let end = SuspendingClock.now + .seconds(5)
        while KittyImageRenderer.decodeBudget.reservedBytes > baseline, SuspendingClock.now < end {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(KittyImageRenderer.decodeBudget.reservedBytes == baseline)

        let other = Self.makeRenderer(device: device, decodeCount: Counter()) { $0() }
        var otherTerminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&otherTerminal, id: 2, byte: 2)
        other.update(table: Self.table(of: otherTerminal), viewport: Self.viewport())
        #expect(other.texture(for: KittyGraphics.ImageID(rawValue: 2)) != nil)
        #expect(KittyImageRenderer.decodeBudget.reservedBytes == baseline)
    }

    @Test("a decode that finishes behind a newer frame is shown, then that frame is decoded")
    func finishedDecodeIsShownBeforeTheNewestFrame() throws {
        let device = try #require(Self.makeDevice())
        final class Gate: @unchecked Sendable {
            var terminal = Terminal(rows: 10, columns: 40)
            var renderer: KittyImageRenderer?
            var queued: [@Sendable () -> Void] = []
            var replaced = false
            /// First byte of each payload actually decoded, in order.
            var decoded: [UInt8] = []
        }
        let gate = Gate()
        let renderer = KittyImageRenderer(
            device: device,
            decodeImage: { data in
                let sample = data.bytes.first ?? 0
                gate.decoded.append(sample)
                if sample == 1, !gate.replaced, let renderer = gate.renderer {
                    MainActor.assumeIsolated {
                        gate.replaced = true
                        Self.placeRGBA(&gate.terminal, id: 1, byte: 255)
                        renderer.update(table: Self.table(of: gate.terminal), viewport: Self.viewport())
                    }
                }
                return KittyImageRenderer.decode(data)
            },
            decodeScheduler: { job in
                if gate.replaced { gate.queued.append(job) } else { job() }
            },
            makeTexture: { device.makeTexture(descriptor: $0) })
        gate.renderer = renderer
        let id = KittyGraphics.ImageID(rawValue: 1)
        Self.placeRGBA(&gate.terminal, id: 1, byte: 1)
        renderer.update(table: Self.table(of: gate.terminal), viewport: Self.viewport())
        let shown = try #require(renderer.texture(for: id), "the finished frame is shown, not discarded")
        #expect(gate.decoded == [1], "the in-flight frame is decoded, not skipped for the newer one")
        let follow = try #require(gate.queued.first)
        follow()
        let newest = try #require(renderer.texture(for: id))
        #expect(shown !== newest)
        #expect(gate.decoded == [1, 255], "the newest frame is decoded after the one already shown")
    }

    @Test("a replacement still decodes while the global decode budget is full")
    func streamingDoesNotWaitOnTheGlobalDecodeBudget() throws {
        let device = try #require(Self.makeDevice())
        let queued = Mutex<[@Sendable () -> Void]>([])
        let installed = Mutex(false)
        let streaming = Self.makeRenderer(device: device, decodeCount: Counter()) { job in
            if installed.withLock({ $0 }) {
                queued.withLock { $0.append(job) }
            } else {
                job()
            }
        }
        var stream = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&stream, id: 1, byte: 1)
        streaming.update(table: Self.table(of: stream), viewport: Self.viewport())
        #expect(streaming.textureCount == 1)
        installed.withLock { $0 = true }

        let otherA = Self.makeRenderer(device: device, decodeCount: Counter()) { job in
            queued.withLock { $0.append(job) }
        }
        let otherB = Self.makeRenderer(device: device, decodeCount: Counter()) { job in
            queued.withLock { $0.append(job) }
        }
        var other = Terminal(rows: 10, columns: 40)
        for id in UInt32(1)...4 { Self.placeRGBA(&other, id: id, byte: 255) }
        otherA.update(table: Self.table(of: other), viewport: Self.viewport())
        otherB.update(table: Self.table(of: other), viewport: Self.viewport())
        #expect(queued.withLock { $0.count } == 2)
        #expect(KittyImageRenderer.decodeBudget.reservedBytes == 2)

        Self.placeRGBA(&stream, id: 1, byte: 9)
        streaming.update(table: Self.table(of: stream), viewport: Self.viewport())
        #expect(queued.withLock { $0.count } == 3, "the pane's own slot admits the replacement")
        #expect(KittyImageRenderer.decodeBudget.reservedBytes == 2, "the replacement did not take a global slot")
        while queued.withLock({ !$0.isEmpty }) {
            queued.withLock { $0.removeFirst() }()
        }
    }

}

extension ImageDecodePipelineTests {
    @Test("deleting the last placement releases its texture and budget")
    func lastPlacementDisappearingReleasesTexture() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let renderer = Self.makeRenderer(device: device, decodeCount: Counter()) { $0() }
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 0xFF)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(renderer.textureCount == 1)
        #expect(renderer.cachedTextureBytes == 16)

        // a=d,d=i — the image and its placements go away. Pruning must run
        // even though the table is now empty (a prune that bails out early
        // on an empty placement list leaks the texture).
        terminal.feed(Array("\u{1B}_Ga=d,d=i,i=1\u{1B}\\".utf8))
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(renderer.textureCount == 0)
        #expect(renderer.cachedTextureBytes == 0)
    }

    @Test("a placement scrolled out of view is not decoded until it scrolls back")
    func offscreenPlacementIsNotDecoded() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let decodeCount = Counter()
        let renderer = Self.makeRenderer(device: device, decodeCount: decodeCount) { $0() }
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 0xFF, control: "c=2,r=1")
        // Scroll the placement far above the viewport.
        terminal.feed(Array(String(repeating: "\r\n", count: 30).utf8))
        let scrollbackCount = terminal.grid.scrollback.count
        #expect(scrollbackCount >= 20)

        renderer.update(
            table: Self.table(of: terminal),
            viewport: Self.viewport(scrollbackTotalPushed: terminal.grid.scrollback.totalPushed))
        #expect(decodeCount.value == 0, "a provably offscreen placement must not decode")
        #expect(renderer.textureCount == 0)

        // Scrolled all the way up, the placement is visible again and the
        // decode happens then.
        renderer.update(
            table: Self.table(of: terminal),
            viewport: Self.viewport(
                offset: scrollbackCount, scrollbackTotalPushed: terminal.grid.scrollback.totalPushed))
        #expect(decodeCount.value == 1)
        #expect(renderer.textureCount == 1)
    }

    @Test("a decode failure is not retried per frame, but a re-transmission is")
    func failureIsPerTransmissionNotPermanent() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let decodeCount = Counter()
        let renderer = Self.makeRenderer(device: device, decodeCount: decodeCount) { $0() }
        var terminal = Terminal(rows: 10, columns: 40)
        // A corrupt PNG (f=100): stored by the core, fails the decode.
        terminal.feed(
            Array("\u{1B}_Ga=T,i=1,f=100;\(Data([UInt8](repeating: 0, count: 32)).base64EncodedString())\u{1B}\\".utf8))

        for _ in 0..<3 {
            renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        }
        #expect(decodeCount.value == 1, "a failed image must not retry the decode every frame")
        #expect(renderer.textureCount == 0)

        // Same id, valid bytes this time: the failure was recorded per
        // transmission, so the re-transmission gets a fresh attempt.
        Self.placeRGBA(&terminal, id: 1, byte: 0xFF)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(decodeCount.value == 2)
        #expect(renderer.textureCount == 1)
    }

    @Test("a finished decode asks the shell for a frame")
    func decodeCompletionRequestsRedraw() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let renderer = Self.makeRenderer(device: device, decodeCount: Counter()) { $0() }
        let notified = Counter()
        renderer.onImagesReady = { notified.value += 1 }
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 0xFF)
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(notified.value == 1)
        // A steady frame with nothing new does not notify again.
        renderer.update(table: Self.table(of: terminal), viewport: Self.viewport())
        #expect(notified.value == 1)
    }
}

// MARK: - Failures that may pass

extension ImageDecodePipelineTests {
    /// The client was told OK long ago: a decode that failed for a reason of
    /// the moment must not lose the image for good.
    @Test("a decode that failed for want of resources is tried again, then given up on")
    func transientDecodeFailureRetries() throws {
        let device = try #require(Self.makeDevice())
        let attempts = Mutex(0)
        let renderer = KittyImageRenderer(
            device: device,
            decodeOutcome: { data in
                attempts.withLock { $0 += 1 }
                _ = data
                return .unavailable
            },
            transientRetryDelay: 0,
            decodeScheduler: { $0() })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 255)
        let viewport = KittyImageRenderer.ImageViewport(
            rows: 10, offset: 0, scrollbackTotalPushed: 0, cellWidth: 8, cellHeight: 16)
        for _ in 0..<10 { renderer.update(table: Self.table(of: terminal), viewport: viewport) }
        // The first try and every retry, and not one more.
        #expect(attempts.withLock { $0 } == KittyImageRenderer.maximumTransientRetries + 1)
    }

    @Test("a decode that recovers installs its image")
    func transientDecodeFailureRecovers() throws {
        let device = try #require(Self.makeDevice())
        let attempts = Mutex(0)
        let renderer = KittyImageRenderer(
            device: device,
            decodeOutcome: { data in
                let attempt = attempts.withLock { $0 += 1; return $0 }
                guard attempt > 1, let image = KittyImageRenderer.decode(data) else { return .unavailable }
                return .decoded(image)
            },
            transientRetryDelay: 0,
            decodeScheduler: { $0() },
            makeTexture: { device.makeTexture(descriptor: $0) })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 255)
        let viewport = KittyImageRenderer.ImageViewport(
            rows: 10, offset: 0, scrollbackTotalPushed: 0, cellWidth: 8, cellHeight: 16)
        renderer.update(table: Self.table(of: terminal), viewport: viewport)
        #expect(renderer.textureCount == 0)
        renderer.update(table: Self.table(of: terminal), viewport: viewport)
        #expect(renderer.textureCount == 1)
    }

    /// Ten seconds of waiting on a GPU that has stopped: on a decode permit,
    /// two of those stopped every pane's images.
    @Test("an upload waiting on the GPU holds no decode permit")
    func uploadWaitReleasesItsPermit() throws {
        let device = try #require(Self.makeDevice())
        let waiting = DispatchSemaphore(value: 0)
        let finish = DispatchSemaphore(value: 0)
        let held = Mutex<Int?>(nil)
        let renderer = KittyImageRenderer(
            device: device,
            decodeScheduler: { work in
                let thread = Thread(block: work)
                thread.start()
            },
            uploadWaitGate: {
                held.withLock { $0 = KittyImageRenderer.decodeBudget.reservedBytes }
                waiting.signal()
                finish.wait()
            })
        let wakes = Mutex(0)
        let wakeAfterInstall = DispatchSemaphore(value: 0)
        renderer.onImagesReady = {
            wakes.withLock { $0 += 1 }
            wakeAfterInstall.signal()
        }
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 255)
        renderer.update(
            table: Self.table(of: terminal),
            viewport: KittyImageRenderer.ImageViewport(
                rows: 10, offset: 0, scrollbackTotalPushed: 0, cellWidth: 8, cellHeight: 16))
        let reached = waiting.wait(timeout: .now() + .seconds(10 * testTimeoutScale))
        try #require(reached == .success)
        #expect(held.withLock { $0 } == 0)
        // Nothing to draw yet, and no wake that says otherwise; then one that does.
        #expect(renderer.textureCount == 0)
        #expect(wakes.withLock { $0 } == 0, "giving up the permit is not the image being ready")
        finish.signal()
        let ready = wakeAfterInstall.wait(timeout: .now() + .seconds(10 * testTimeoutScale))
        #expect(ready == .success, "an image must ask for the frame that draws it")
        #expect(renderer.textureCount == 1)
    }

    @Test("bytes that are no image are refused once")
    func refusedDecodeIsNotRetried() throws {
        let device = try #require(Self.makeDevice())
        let attempts = Mutex(0)
        let renderer = KittyImageRenderer(
            device: device,
            decodeOutcome: { _ in attempts.withLock { $0 += 1 }; return .refused },
            transientRetryDelay: 0,
            decodeScheduler: { $0() })
        var terminal = Terminal(rows: 10, columns: 40)
        Self.placeRGBA(&terminal, id: 1, byte: 255)
        let viewport = KittyImageRenderer.ImageViewport(
            rows: 10, offset: 0, scrollbackTotalPushed: 0, cellWidth: 8, cellHeight: 16)
        for _ in 0..<4 { renderer.update(table: Self.table(of: terminal), viewport: viewport) }
        #expect(attempts.withLock { $0 } == 1)
    }

    @Test("a helper that cannot start is the machine's fault; a clean refusal is the bytes'")
    func decoderOutcomes() throws {
        let png = Array(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAEBgIApD5fRAAAAABJRU5ErkJggg==")!)
        if case .unavailable = ImageDecoderProcess.decodeOutcome(png, helper: "/nonexistent") {} else {
            Issue.record("a helper that will not start says nothing of the bytes")
        }
        if case .unavailable = ImageDecoderProcess.decodeOutcome(png, helper: nil) {} else {
            Issue.record("no helper says nothing of the bytes")
        }
        if case .refused = ImageDecoderProcess.decodeOutcome(Array("not a png".utf8)) {} else {
            Issue.record("bytes without a header are refused outright")
        }
    }
}
