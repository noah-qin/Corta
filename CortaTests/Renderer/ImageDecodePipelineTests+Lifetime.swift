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
