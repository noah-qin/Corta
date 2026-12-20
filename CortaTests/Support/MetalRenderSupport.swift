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

import CoreGraphics
import CoreText
import CortaTerminal
import Foundation
import ImageIO
import Metal
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Corta

/// The one render target every Metal suite draws into.
///
/// One shared helper rather than each suite force-unwrapping `makeTexture`:
/// a descriptor Metal refuses aborts the whole test runner inside
/// `-[MTLTextureDescriptorInternal validateWithDevice:]`, taking four
/// hundred unrelated tests with it, and the crash report carries no
/// dimensions — so the next run learns nothing about what was wrong.
/// The size is checked here, and a bad one fails its own test with the
/// numbers in the message.
enum MetalRenderTarget {

    /// The largest 2D texture any Metal GPU family in the deployment target
    /// supports. A descriptor past it is a test computing a size wrongly,
    /// not a device this project has to accommodate.
    static let maximumDimension = 16384

    /// Whether this machine can render at all. Metal 4 is the only renderer
    /// (#109), so every suite that draws — or opens a pane, which builds a
    /// renderer before it starts a session — needs it.
    ///
    /// The hosted `macos-26` runner answers **no**: its GPU is an "Apple
    /// Paravirtual device" reporting only `MTLGPUFamily.apple5` (issue
    /// #107, measured 2026-09-25). Those suites carry
    /// `.enabled(if: MetalRenderTarget.supportsMetal4, …)` so a run without
    /// the family reports them as *skipped, with the reason* — an early
    /// `return` made them indistinguishable from tests that ran and passed,
    /// which is how they went unexecuted on CI for the whole of 1.0.
    static let supportsMetal4: Bool = {
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        return Metal4Backend.isSupported(by: device)
    }()

    /// The reason a skipped Metal 4 test prints.
    static let metal4Requirement: Comment =
        "requires a GPU reporting MTLGPUFamily.metal4; see docs/TESTING.md"

    /// A colour render target of exactly `width` x `height`, in the format
    /// and storage mode every render suite here uses.
    ///
    /// A degenerate or absurd size fails the test that asked for it — with
    /// the numbers in the message — and the run continues on a 1x1 stand-in.
    /// Handing the numbers straight to Metal instead ends the process.
    /// One pixel of a `bgra8Unorm` target, as RGBA.
    struct Pixel: Equatable {
        var r: UInt8
        var g: UInt8
        var b: UInt8
        var a: UInt8
    }

    static func pixel(of texture: MTLTexture, x: Int, y: Int) -> Pixel {
        var bytes = [UInt8](repeating: 0, count: 4)
        texture.getBytes(&bytes, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return Pixel(r: bytes[2], g: bytes[1], b: bytes[0], a: bytes[3])
    }

    static func make(
        device: MTLDevice, width: Int, height: Int,
        reportInvalidSize: (Comment) -> Void = { Issue.record($0) }
    ) -> MTLTexture {
        // A 1x1 stand-in, not a clamp. Clamping an absurd request down to
        // the maximum would still allocate a 16384-wide texture to satisfy a
        // test that has already been told it asked for the wrong thing — and
        // on a device that refuses that allocation it would end the process,
        // which is the failure mode this type exists to remove.
        if !isValid(width) || !isValid(height) {
            reportInvalidSize(
                """
                invalid render target \(width)x\(height): dimensions must be \
                between 1 and \(maximumDimension). Continuing on a 1x1 target \
                so the rest of the run still reports.
                """)
            return standIn(device: device)
        }
        guard let texture = texture(device: device, width: width, height: height) else {
            // Valid but unallocatable — a size past what this particular
            // device will give out. Reported the same way and continued the
            // same way, since the run has more to say than this one texture.
            Issue.record("the device refused a \(width)x\(height) render target")
            return standIn(device: device)
        }
        return texture
    }

    private static func standIn(device: MTLDevice) -> MTLTexture {
        guard let texture = texture(device: device, width: 1, height: 1) else {
            // A device that cannot allocate one pixel cannot render anything,
            // which is the same deliberate assertion `GlyphAtlas` makes when
            // even its minimum atlas fails.
            preconditionFailure("Metal device refused a 1x1 render target")
        }
        return texture
    }

    private static func texture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: QuadPipelineCache.pixelFormat, width: width, height: height,
            mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        // Shared: on Apple silicon the CPU reads what the GPU wrote once the
        // frame completes, with no blit to synchronise it (D21).
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    private static func isValid(_ dimension: Int) -> Bool {
        dimension > 0 && dimension <= maximumDimension
    }

    /// Attaches a PNG snapshot of `texture` to the current test's failure
    /// report. A pixel-coverage assertion that fails says *that* a
    /// pixel was wrong, never what actually got drawn — reproducing one
    /// meant re-running the test under a debugger to inspect the texture by
    /// hand. Silent on success: an attachment on every passing run would
    /// bury the failures it exists to make visible.
    ///
    /// `texture` must already be readable on the CPU — its frame completed —
    /// the same precondition every caller already meets before reading
    /// pixels for its own assertion.
    static func attachPNG(_ texture: MTLTexture, named name: String) {
        guard let data = pngData(of: texture) else { return }
        Attachment.record([UInt8](data), named: name)
    }

    private static func pngData(of texture: MTLTexture) -> Data? {
        let width = texture.width, height = texture.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        // The render targets here are BGRA in memory; spelling that out in
        // the bitmap info is what keeps the channels from coming out
        // swapped in the PNG.
        guard
            let cgImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(
                    rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let mutableData = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                mutableData, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }
}

/// How long a test waits for a frame's commit feedback: a ceiling, scaled on
/// a loaded machine (`testTimeoutScale`), never a sleep.
let frameCompletionTimeout: DispatchTimeInterval = .seconds(Int(10 * testTimeoutScale))

extension Metal4Backend {
    /// One offscreen frame of `draws` into `target`, waited for. Returns
    /// false if its commit feedback never arrived, or the frame was dropped.
    @discardableResult
    func renderFrameAndWait(
        into target: MTLTexture,
        clearColor: MTLClearColor = MTLClearColorMake(0, 0, 0, 1),
        _ draws: (Metal4Backend) -> Void = { _ in }
    ) -> Bool {
        beginFrame(target: target, clearColor: clearColor, label: "Corta.test")
        draws(self)
        let done = DispatchSemaphore(value: 0)
        let drawn = Mutex(false)
        endFrame(presenting: nil) { error in
            drawn.withLock { $0 = error == nil }
            done.signal()
        }
        return done.wait(timeout: .now() + frameCompletionTimeout) == .success
            && drawn.withLock { $0 }
    }
}

extension FrameTarget {
    /// A frame cleared to opaque black, as most render tests draw.
    init(texture: MTLTexture, rect: CGRect, drawableSize: CGSize) {
        self.init(
            texture: texture, rect: rect, drawableSize: drawableSize,
            clearColor: MTLClearColorMake(0, 0, 0, 1))
    }
}

extension TerminalRenderer {
    /// `render` into `target`, waited for, so its pixels can be read.
    /// Records an issue if the frame never completed.
    func renderAndWait(
        grid: Grid,
        scrollOffset: Int = 0,
        cursorVisible: Bool,
        selection: TerminalSelection?,
        searchMatches: [TerminalSelection] = [],
        currentSearchMatchIndex: Int? = nil,
        hoveredLink: TerminalSelection? = nil,
        indexedOverrides: IndexedColorOverrides = [:],
        indexedOverridesGeneration: UInt64 = 0,
        into frame: FrameTarget,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<(any Error)?>(nil)
        render(
            grid: grid, scrollOffset: scrollOffset, cursorVisible: cursorVisible,
            selection: selection, searchMatches: searchMatches,
            currentSearchMatchIndex: currentSearchMatchIndex, hoveredLink: hoveredLink,
            indexedOverrides: indexedOverrides,
            indexedOverridesGeneration: indexedOverridesGeneration,
            into: frame
        ) { error in
            failure.withLock { $0 = error }
            done.signal()
        }
        guard done.wait(timeout: .now() + frameCompletionTimeout) == .success else {
            Issue.record("the frame never completed", sourceLocation: sourceLocation)
            return
        }
        if let error = failure.withLock({ $0 }) {
            Issue.record("the frame failed: \(error)", sourceLocation: sourceLocation)
        }
    }
}

/// A Menlo 14 renderer and a target sized to a `columns × rows` grid, for
/// tests that sample a frame's pixels. `nil` without a Metal device.
struct RenderFixture {
    let renderer: TerminalRenderer
    let width: Int
    let height: Int

    init?(columns: Int = 10, rows: Int = 4) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        renderer = try TerminalRenderer(device: device, font: font, scale: 1)
        width = Int(renderer.metrics.cellWidth * CGFloat(columns))
        height = Int(renderer.metrics.cellHeight * CGFloat(rows))
    }

    /// The centre of a cell in the target.
    func cellCenter(column: Int, row: Int) -> (x: Int, y: Int) {
        (
            x: Int((Float(column) + 0.5) * Float(renderer.metrics.cellWidth)),
            y: Int((Float(row) + 0.5) * Float(renderer.metrics.cellHeight))
        )
    }
}

/// The guard itself, since everything else in `CortaTests` now depends on it
/// to fail rather than to abort.
@MainActor
@Suite(.serialized, .metalSerialized) struct MetalRenderTargetTests {

    @Test("a degenerate size fails its own test instead of the whole run")
    func degenerateSizeIsRecordedNotFatal() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let limit = MetalRenderTarget.maximumDimension
        for (width, height) in [(0, 10), (10, 0), (-4, 10), (10, -4), (limit + 1, 10), (10, limit + 1)] {
            var reports: [String] = []
            let texture = MetalRenderTarget.make(device: device, width: width, height: height) {
                reports.append($0.rawValue)
            }
            // Only capture the size diagnostic. A bad fallback must fail this test.
            #expect(reports.count == 1)
            let report = try #require(reports.first)
            #expect(report.contains("invalid render target \(width)x\(height):"))
            #expect(report.contains("between 1 and \(limit)"))
            #expect(texture.width == 1)
            #expect(texture.height == 1)
            #expect(texture.pixelFormat == QuadPipelineCache.pixelFormat)
        }
    }

    @Test("a valid size is passed through unchanged")
    func validSizeIsNotClamped() {
        guard let device = MTLCreateSystemDefaultDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let texture = MetalRenderTarget.make(device: device, width: 64, height: 32)
        #expect(texture.width == 64)
        #expect(texture.height == 32)
        #expect(texture.pixelFormat == QuadPipelineCache.pixelFormat)
    }
}
