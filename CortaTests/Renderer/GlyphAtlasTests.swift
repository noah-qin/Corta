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
import Foundation
import Metal
import Testing

@testable import Corta

/// `.serialized`: these build a `GlyphAtlas`, which is single-threaded
/// by design — see the type's comment.
@MainActor
@Suite(.serialized, .metalSerialized) struct GlyphAtlasTests {
    @Test("oversized clusters are rejected before shaping and oversized ink never evicts")
    func rejectedGlyphsDoNotThrash() throws {
        let device = try #require(Self.makeDevice())
        let font = CTFontCreateWithName("Menlo" as CFString, 10000, nil)
        let atlas = try GlyphAtlas(device: device, font: font)
        let generation = atlas.generation
        for _ in 0..<10 {
            #expect(atlas.glyph(forCluster: Array(repeating: 0x301, count: 1000), style: .regular) == nil)
            _ = atlas.glyph(forASCII: 0x57, style: .regular)
        }
        #expect(atlas.shapingHits == 0)
        #expect(atlas.generation == generation)
    }

    @Test("a frame's shaping budget defers the rest rather than shaping them")
    func shapingBudgetDefers() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil))
        atlas.beginFrame(shapingBudget: 2)
        #expect(atlas.glyph(shaping: 0x4E00, style: .regular) != nil)
        #expect(atlas.glyph(forCluster: [0x61, 0x301], style: .regular) != nil)
        #expect(atlas.glyph(shaping: 0x4E01, style: .regular) == nil)
        #expect(atlas.deferredShaping)
        #expect(atlas.glyph(shaping: 0x4E00, style: .regular) != nil, "a cached glyph costs no budget")
        #expect(atlas.glyph(forASCII: 0x41, style: .regular) != nil, "ASCII is outside the budget")
        atlas.beginFrame(shapingBudget: 2)
        #expect(!atlas.deferredShaping)
        #expect(atlas.glyph(shaping: 0x4E01, style: .regular) != nil, "a deferred glyph was not cached as missing")
    }

    @Test("a frame's shaping time defers the rest once spent, after at least one shape")
    func shapingTimeDefers() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil))
        atlas.beginFrame(shapingBudget: .max, timeBudget: .zero)
        #expect(atlas.glyph(shaping: 0x4E00, style: .regular) != nil, "a frame always gets one shape")
        #expect(!atlas.deferredShaping)
        #expect(atlas.glyph(shaping: 0x4E01, style: .regular) == nil)
        #expect(atlas.deferredShaping)
        #expect(atlas.glyph(shaping: 0x4E00, style: .regular) != nil, "a cached glyph costs no time")
        atlas.beginFrame(shapingBudget: .max, timeBudget: .seconds(60))
        #expect(atlas.glyph(shaping: 0x4E01, style: .regular) != nil)
        #expect(atlas.glyph(shaping: 0x4E02, style: .regular) != nil)
        #expect(!atlas.deferredShaping)
    }

    @Test("every atlas draws on one shaping budget per refresh, and a new refresh restarts it")
    func shapingTimeIsSharedPerRefresh() throws {
        let device = try #require(Self.makeDevice())
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let first = try GlyphAtlas(device: device, font: font)
        let second = try GlyphAtlas(device: device, font: font)
        GlyphAtlas.noteRefresh(1)
        first.beginFrame(shapingBudget: .max, timeBudget: .seconds(60))
        for scalar in UInt32(0x4E00)..<0x4E10 { #expect(first.glyph(shaping: scalar, style: .regular) != nil) }
        first.endFrame()
        let spent = GlyphAtlas.shapingTimeSpent(at: .now)
        #expect(spent > .zero)
        // Sixteen shapes' worth: one of its own cannot have spent it, so the
        // deferral is the other atlas's spending.
        second.beginFrame(shapingBudget: .max, timeBudget: spent)
        #expect(second.glyph(shaping: 0x4E20, style: .regular) != nil, "a frame always gets one shape")
        #expect(second.glyph(shaping: 0x4E21, style: .regular) == nil)
        #expect(second.deferredShaping)
        second.endFrame()
        GlyphAtlas.noteRefresh(2)
        // The ledger itself, not a second shape racing the first one's time:
        // on a loaded machine one shape can outlast sixteen measured earlier.
        #expect(GlyphAtlas.shapingTimeSpent(at: .now) == .zero, "a new refresh starts the budget afresh")
        second.beginFrame(shapingBudget: .max, timeBudget: .seconds(60))
        #expect(second.glyph(shaping: 0x4E21, style: .regular) != nil)
        #expect(second.glyph(shaping: 0x4E22, style: .regular) != nil)
        second.endFrame()
        GlyphAtlas.noteRefresh(0)
    }

    @Test("between frames a lookup is unlimited, whatever the last frame spent")
    func endFrameRestoresUnlimitedShaping() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil))
        atlas.beginFrame(shapingBudget: 1)
        _ = atlas.glyph(shaping: 0x4E30, style: .regular)
        #expect(atlas.glyph(shaping: 0x4E31, style: .regular) == nil)
        atlas.endFrame()
        #expect(atlas.glyph(shaping: 0x4E31, style: .regular) != nil)
        #expect(atlas.glyph(shaping: 0x4E32, style: .regular) != nil)
    }

    @Test("color-page eviction invalidates emoji keys and preserves shaped keys")
    func emojiCacheFollowsOwningPage() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(
            device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil), atlasPixelSize: 64)
        _ = atlas.glyph(shaping: 0x4E00, style: .regular)
        let first = try #require(atlas.glyph(shaping: 0x1F600, style: .regular))
        #expect(first.isColor)
        for scalar in UInt32(0x1F601)...UInt32(0x1F64F) {
            _ = atlas.glyph(shaping: scalar, style: .regular)
            if atlas.evictionCount > 0 { break }
        }
        #expect(atlas.evictionCount > 0)
        let hits = atlas.shapingHits
        _ = atlas.glyph(shaping: 0x4E00, style: .regular)
        #expect(atlas.shapingHits == hits)
        _ = atlas.glyph(shaping: 0x1F600, style: .regular)
        #expect(atlas.shapingHits == hits + 1, "evicted color texels must not have a cache hit")
    }

    /// The cold-startup measurement
    /// (the B12 render diagnostics record, 2026-09-13): records
    /// `GlyphAtlas.init`'s cost and the cost of the first screenful of
    /// ordinary text afterward. A bounded eager ASCII prewarm (every
    /// printable column × all four styles, at `init`) was built and measured
    /// against this test and made things worse, not better — see the doc's
    /// numbers — so it was not kept; this test is what caught that, and
    /// stays as the harness for anyone re-evaluating a warm-up strategy
    /// later. Not an assertion, same reasoning as `FrameCPUBaselineTests`:
    /// the result is the point, written to a file so it survives outside
    /// the ephemeral test log.
    @Test func measureColdStartupAndFirstFrameCost() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)

        let initStart = DispatchTime.now()
        let atlas = try GlyphAtlas(device: device, font: font)
        let initMs =
            Double(DispatchTime.now().uptimeNanoseconds - initStart.uptimeNanoseconds) / 1_000_000

        // Simulates the first screenful of ordinary text: every printable
        // ASCII column in the plain style, the common case a cold launch or
        // a live font change actually redraws first.
        let firstFrameStart = DispatchTime.now()
        for _ in 0..<120 {
            for scalar in UInt32(0x20)...UInt32(0x7E) {
                _ = atlas.glyph(forASCII: scalar, style: .regular)
            }
        }
        let firstFrameMs =
            Double(DispatchTime.now().uptimeNanoseconds - firstFrameStart.uptimeNanoseconds)
            / 1_000_000

        let report =
            "glyph atlas cold init: \(String(format: "%.3f", initMs)) ms\n"
            + "first simulated frame (120 columns of printable ASCII, "
            + "plain style): \(String(format: "%.3f", firstFrameMs)) ms\n"
        Attachment.record(Array(report.utf8), named: "corta-atlas-cold-startup-baseline.txt")
        if let outputPath = ProcessInfo.processInfo.environment["CORTA_ATLAS_BASELINE_OUTPUT"] {
            try report.write(toFile: outputPath, atomically: true, encoding: .utf8)
        }
        #expect(initMs >= 0)  // always true; the measurement is the point
    }

    /// A committed frame recorded UVs into the atlas's textures, and a font
    /// change rewrote them before the GPU read them: the old frame drew the
    /// new font's glyphs. While frames are in flight the atlas moves to
    /// fresh textures and leaves the old ones as they were.
    @Test("a reset while frames are in flight leaves the queued frames' texture untouched")
    func resetInFlightKeepsOldTexture() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(
            device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil),
            atlasPixelSize: 256)
        var retired: [ObjectIdentifier] = []
        atlas.onTextureRetired = { retired.append(ObjectIdentifier($0)) }
        _ = atlas.glyph(forASCII: 0x41, style: .regular)
        let before = atlas.texture
        let snapshot = Self.bytes(of: before)

        atlas.texturesInUse = { true }
        atlas.reset(font: CTFontCreateWithName("Menlo" as CFString, 30, nil))
        _ = atlas.glyph(forASCII: 0x4D, style: .regular)
        #expect(atlas.texture !== before)
        #expect(Self.bytes(of: before) == snapshot)
        #expect(retired.contains(ObjectIdentifier(before)))

        // With nothing in flight it rewrites in place, as it always did.
        atlas.texturesInUse = { false }
        let current = atlas.texture
        atlas.reset(font: CTFontCreateWithName("Menlo" as CFString, 14, nil))
        #expect(atlas.texture === current)
    }

    @Test("an eviction while frames are in flight copies the surviving page and spares the old texture")
    func evictionInFlightKeepsOldTexture() throws {
        let device = try #require(Self.makeDevice())
        let atlas = try GlyphAtlas(
            device: device, font: CTFontCreateWithName("Menlo" as CFString, 14, nil),
            atlasPixelSize: 64)
        _ = atlas.glyph(forASCII: 0x41, style: .regular)
        let before = atlas.texture
        var atRetirement: [UInt8]?
        atlas.onTextureRetired = { atRetirement = Self.bytes(of: $0) }
        atlas.texturesInUse = { true }
        let evictions = atlas.evictionCount
        var scalar: UInt32 = 0x4E00
        while atlas.evictionCount == evictions, scalar < 0x4F00 {
            _ = atlas.glyph(shaping: scalar, style: .regular)
            scalar += 1
        }
        #expect(atlas.evictionCount > evictions)
        #expect(atlas.texture !== before)
        // Glyphs shaped after the eviction land in the new texture only.
        for extra in scalar..<(scalar + 3) { _ = atlas.glyph(shaping: extra, style: .regular) }
        let snapshot = try #require(atRetirement)
        #expect(Self.bytes(of: before) == snapshot)
        // The ASCII page, the top half, came along to the new texture.
        let half = before.width * (before.height / 2)
        #expect(Array(Self.bytes(of: atlas.texture).prefix(half)) == Array(snapshot.prefix(half)))
    }

    private static func bytes(of texture: MTLTexture) -> [UInt8] {
        let bytesPerRow = texture.width * (texture.pixelFormat == .bgra8Unorm ? 4 : 1)
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(
                base, bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return bytes
    }

    private static func makeDevice() -> MTLDevice? { MTLCreateSystemDefaultDevice() }

    @Test func asciiPathNeverCallsIntoShaping() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        for scalar in UInt32(0x21)...UInt32(0x7E) {
            _ = atlas.glyph(forASCII: scalar, style: .regular)
        }

        #expect(atlas.fastPathHits > 0)
        #expect(atlas.shapingHits == 0)
    }
}

extension GlyphAtlasTests {
    @Test func nonASCIIGoesThroughTheShapingCacheAndIsCachedAfterOnce() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        _ = atlas.glyph(shaping: 0x4E2D, style: .regular)  // 中
        #expect(atlas.shapingHits == 1)
        _ = atlas.glyph(shaping: 0x4E2D, style: .regular)
        #expect(atlas.shapingHits == 1)  // second lookup is a cache hit
    }

    /// Core Text's cascade list: Menlo has no CJK ideograph, so the
    /// shaped run must resolve to a fallback font and rasterise with *that*
    /// font (glyph ids are per-font; drawing with the requested font drew the
    /// wrong outlines).
    @Test func cjkShapesThroughTheFontCascadeList() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        let info = atlas.glyph(shaping: 0x4E2D, style: .regular)  // 中
        #expect(info != nil)
        #expect(info?.size != .zero)
        #expect(atlas.fallbackHits > 0, "expected the CJK run to resolve to a fallback font")
    }

    /// A ZWJ family emoji is one cluster: it shapes into a single
    /// glyph run in the emoji font, so its bitmap is one emoji wide, not one
    /// per family member.
    @Test func zwjFamilyEmojiShapesAsOneGlyphRun() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        // 👨‍👩‍👧‍👦 = 👨 ZWJ 👩 ZWJ 👧 ZWJ 👦
        let family: [UInt32] = [0x1F468, 0x200D, 0x1F469, 0x200D, 0x1F467, 0x200D, 0x1F466]
        guard let familyInfo = atlas.glyph(forCluster: family, style: .regular),
            let singleInfo = atlas.glyph(shaping: 0x1F468, style: .regular),
            familyInfo.size != .zero, singleInfo.size != .zero
        else {
            Issue.record("emoji cluster failed to shape in this environment")
            return
        }
        #expect(familyInfo.size.x < singleInfo.size.x * 2, "a ZWJ family is one glyph, not four")

        let hits = atlas.shapingHits
        _ = atlas.glyph(forCluster: family, style: .regular)
        #expect(atlas.shapingHits == hits, "the cluster shaping cache must hit on a repeat lookup")
    }

    /// A combining-mark cluster (`GraphemeTable`'s other tenant) shapes
    /// through the same path.
    @Test func combiningClusterShapesAndIsCached() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        let info = atlas.glyph(forCluster: [0x65, 0x301], style: .regular)  // e + combining acute
        #expect(info != nil)
        #expect(info?.size != .zero)
        let hits = atlas.shapingHits
        _ = atlas.glyph(forCluster: [0x65, 0x301], style: .regular)
        #expect(atlas.shapingHits == hits)
    }

    /// Atlas eviction (`DESIGN.md` §7.4): when the page fills, the atlas
    /// resets — caches cleared, allocator rewound, `generation` bumped — and
    /// previously issued glyphs re-rasterise on their next lookup.
    @Test func exhaustingTheAtlasEvictsAndReRasterises() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        // A 64×64 page holds only a handful of 14 pt CJK glyphs.
        let atlas = try GlyphAtlas(device: device, font: font, atlasPixelSize: 64)

        let first = atlas.glyph(shaping: 0x4E00, style: .regular)  // 一
        #expect(first != nil)

        for i: UInt32 in 0..<40 {
            _ = atlas.glyph(shaping: 0x4E00 + i, style: .regular)
            if atlas.evictionCount > 0 { break }
        }
        #expect(atlas.evictionCount > 0, "40 CJK glyphs must overflow a 64x64 page")
        #expect(atlas.generation == atlas.evictionCount)

        // A glyph issued before the reset is a cache miss now and
        // re-rasterises into the rewound allocator.
        let again = atlas.glyph(shaping: 0x4E00, style: .regular)
        #expect(again != nil)
        #expect(again?.size != .zero)
    }

    // MARK: - Independent pages

    /// The actual point of splitting the atlas into pages: exhausting the
    /// shaped (CJK/cluster) page must not evict the ASCII page's cache —
    /// with one allocator and one cache pair per texture, any one of them
    /// filling up would reset everything sharing its texture.
    @Test func exhaustingTheShapedPageDoesNotEvictASCII() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font, atlasPixelSize: 64)

        _ = atlas.glyph(forASCII: UInt32(Character("A").asciiValue!), style: .regular)
        let asciiHitsBeforeOverflow = atlas.fastPathHits

        for i: UInt32 in 0..<80 {
            _ = atlas.glyph(shaping: 0x4E00 + i, style: .regular)
            if atlas.evictionCount > 0 { break }
        }
        #expect(atlas.evictionCount > 0, "80 CJK glyphs must overflow the shaped page's half of a 64x64 atlas")

        // A cache hit on 'A' does not call into the fast-path lookup at all
        // (`glyph(forASCII:)` returns before touching `fastPathHits`), so if
        // the ASCII page survived the shaped page's eviction, this count is
        // unchanged.
        _ = atlas.glyph(forASCII: UInt32(Character("A").asciiValue!), style: .regular)
        #expect(
            atlas.fastPathHits == asciiHitsBeforeOverflow,
            "the ASCII cache must have survived the shaped page's eviction")
    }

    /// The same claim in the other direction: exhausting the ASCII page
    /// must not evict already-cached CJK content.
    @Test func exhaustingTheASCIIPageDoesNotEvictShapedContent() throws {
        guard let device = Self.makeDevice() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let font = CTFontCreateWithName("Menlo" as CFString, 14, nil)
        let atlas = try GlyphAtlas(device: device, font: font, atlasPixelSize: 64)

        _ = atlas.glyph(shaping: 0x4E00, style: .regular)
        let shapingHitsBeforeOverflow = atlas.shapingHits

        // Every printable ASCII scalar, across all four styles, repeatedly —
        // enough distinct glyphs to overflow the ASCII page's half of a
        // small atlas (bold and italic synthesise wider strokes than a
        // single pass of the printable range alone reliably overflows).
        outer: for _ in 0..<4 {
            for scalar in UInt32(0x21)...UInt32(0x7E) {
                for style: GlyphAtlas.Style in [.regular, .bold, .italic, .boldItalic] {
                    _ = atlas.glyph(forASCII: scalar, style: style)
                    if atlas.evictionCount > 0 { break outer }
                }
            }
        }
        #expect(
            atlas.evictionCount > 0,
            "four styles of the printable ASCII range must overflow the ASCII page's half of a 64x64 atlas")

        _ = atlas.glyph(shaping: 0x4E00, style: .regular)
        #expect(
            atlas.shapingHits == shapingHitsBeforeOverflow,
            "the shaped-page cache must have survived the ASCII page's eviction")
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func aGlyphProducesInkInsideItsCellAndNoneOutside() throws {
        let device = try #require(Self.makeDevice())
        let backend = try Metal4Backend(device: device)
        let font = CTFontCreateWithName("Menlo" as CFString, 32, nil)
        let atlas = try GlyphAtlas(device: device, font: font)

        guard let info = atlas.glyph(forASCII: UInt32(Character("X").asciiValue!), style: .bold),
            info.size != .zero
        else {
            Issue.record("'X' rasterised to an empty glyph")
            return
        }

        let cellWidth: Float = 40, cellHeight: Float = 40
        let instance = QuadInstance(
            origin: .init(info.bearing.x, cellHeight - info.bearing.y - info.size.y),
            size: info.size, color: .init(1, 1, 1, 1), atlasIndex: info.atlasIndex)

        let target = MetalRenderTarget.make(
            device: device, width: Int(cellWidth), height: Int(cellHeight))

        #expect(
            backend.renderFrameAndWait(into: target) {
                $0.drawGlyphQuads(
                    [instance], atlas: atlas.texture, atlasRects: atlas.atlasRects,
                    rect: CGRect(x: 0, y: 0, width: Double(cellWidth), height: Double(cellHeight)),
                    drawableSize: CGSize(width: Double(cellWidth), height: Double(cellHeight)))
            })

        // Sample the centre of the glyph's own quad, not the cell's — a
        // narrow or off-centre glyph like 'X' at this size does not
        // necessarily reach the middle of an oversized cell.
        let sampleX = Int((instance.origin.x + instance.size.x / 2).rounded())
        let sampleY = Int((instance.origin.y + instance.size.y / 2).rounded())
        let centre = MetalRenderTarget.pixel(of: target, x: sampleX, y: sampleY)
        let corner = MetalRenderTarget.pixel(of: target, x: 1, y: 1)
        #expect(centre.r > 0, "expected ink at the centre of a rasterised 'X'")
        #expect(corner.r == 0, "expected background outside the glyph's ink")
    }
}
