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

/// Single-scalar BMP direct-lookup fast path, L1 direct-mapped cache helpers,
/// and reusable scratch `CGContext` storage for `GlyphAtlas`.
nonisolated extension GlyphAtlas {
    static let grayColorSpace = CGColorSpaceCreateDeviceGray()
    static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    /// Pre-resolves outline fallback fonts indexed by `[scriptIndex][styleIndex]`,
    /// where scriptIndex is 0 (base), 1 (kana), 2 (hangul).
    static func resolveOutlineFallbacks(
        fonts: [CTFont], size: CGFloat, cjk: String?
    ) -> [[[OutlineFallback]]] {
        let leads: [TerminalFont.CJKLead] = [TerminalFont.localeLead, .japanese, .korean]
        return leads.map { lead in
            (UInt8(0)...UInt8(3)).map { rawStyle in
                // Match `TerminalFont.pinningCascadeList`: synthetic bold keeps
                // the regular cascade because its stroke thickens fallbacks too.
                let isBold = CTFontGetSymbolicTraits(fonts[Int(rawStyle)]).contains(.traitBold)
                let descriptors = TerminalFont.cascade(lead: lead, bold: isBold, cjk: cjk)
                var list: [OutlineFallback] = []
                list.reserveCapacity(descriptors.count)
                for descriptor in descriptors {
                    let restricted = CTFontDescriptorCopyAttribute(
                        descriptor, kCTFontCharacterSetAttribute) != nil
                    let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
                    if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) { continue }
                    let psName = CTFontCopyPostScriptName(font) as String
                    if psName.hasPrefix("AppleColorEmoji") { continue }
                    list.append(OutlineFallback(font: font, cjkOnly: restricted))
                }
                return list
            }
        }
    }

    /// Direct `CTFontGetGlyphsForCharacters` path for a single BMP non-ASCII
    /// scalar when it resolves cleanly in the requested face or a pre-resolved
    /// outline fallback. Returns nil for symbols that need centring, emoji,
    /// surrogates, or characters absent from the pinned outline list.
    func directShapeBMP(_ scalar: UInt32, style: Style) -> (runs: [ShapedRun], sawNotdef: Bool)? {
        guard scalar < 0x10000, !(0xD800...0xDFFF).contains(scalar) else { return nil }
        var utf16 = UniChar(scalar)
        guard !Self.isStandaloneSymbol([utf16]) else { return nil }
        let styleIndex = Int(style.rawValue)
        let (scriptIndex, requested) = scriptFont(for: scalar, styleIndex: styleIndex)
        var glyph: CGGlyph = 0
        if !CTFontGetSymbolicTraits(requested).contains(.traitColorGlyphs),
            CTFontGetGlyphsForCharacters(requested, &utf16, &glyph, 1), glyph != 0
        {
            return ([ShapedRun(glyphs: [glyph], positions: [.zero], font: requested, isColor: false)], false)
        }
        guard options.fallback else { return ([], true) }
        guard outlineFallbacks.indices.contains(scriptIndex),
            outlineFallbacks[scriptIndex].indices.contains(styleIndex)
        else { return nil }
        let isCJK = TerminalFont.isCJKCharacter(scalar)
        for fallback in outlineFallbacks[scriptIndex][styleIndex] {
            if fallback.cjkOnly && !isCJK { continue }
            glyph = 0
            if CTFontGetGlyphsForCharacters(fallback.font, &utf16, &glyph, 1), glyph != 0 {
                fallbackHits += 1
                return ([ShapedRun(glyphs: [glyph], positions: [.zero], font: fallback.font, isColor: false)], false)
            }
        }
        return nil
    }

    private func scriptFont(for scalar: UInt32, styleIndex: Int) -> (Int, CTFont) {
        switch scalar {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F:
            return (1, kanaFonts[styleIndex])
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF:
            return (2, hangulFonts[styleIndex])
        default:
            return (0, fonts[styleIndex])
        }
    }

    func scratchContext(color: Bool) -> CGContext? {
        let size = Self.scratchBitmapSize
        if color {
            if let existing = colorScratchContext { return existing }
            let created = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size * 4, space: Self.rgbColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
            colorScratchContext = created
            return created
        }
        if let existing = grayScratchContext { return existing }
        let created = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size, space: Self.grayColorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue)
        grayScratchContext = created
        return created
    }

    /// Runs `draw` into either the reusable scratch context or a one-off
    /// context for oversized glyphs, returning the pixel buffer and row stride
    /// to upload.
    func renderIntoContext(
        width: Int, height: Int, color: Bool, draw: (CGContext) -> Void
    ) -> (pointer: UnsafeMutableRawPointer, bytesPerRow: Int)? {
        let useScratch = width <= Self.scratchBitmapSize && height <= Self.scratchBitmapSize
        let context: CGContext? = useScratch
            ? scratchContext(color: color)
            : CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: color ? width * 4 : width,
                space: color ? Self.rgbColorSpace : Self.grayColorSpace,
                bitmapInfo: color
                    ? CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    : CGImageAlphaInfo.none.rawValue)
        guard let context, let data = context.data else { return nil }
        let bytesPerRow = context.bytesPerRow
        if useScratch {
            let uploadPointer = data.advanced(by: (Self.scratchBitmapSize - height) * bytesPerRow)
            uploadPointer.initializeMemory(as: UInt8.self, repeating: 0, count: height * bytesPerRow)
            context.saveGState()
            draw(context)
            context.restoreGState()
            return (uploadPointer, bytesPerRow)
        }
        draw(context)
        return (data, bytesPerRow)
    }

    func clearShapedDirectCache() {
        let empty = ShapedCacheSlot(key: .max, info: GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero))
        shapedDirectCache.update(repeating: empty)
    }

    /// Non-ASCII single scalars, shaped once per key.
    func glyph(shaping scalar: UInt32, style: Style) -> GlyphInfo? {
        let packedKey = UInt64(style.rawValue) << 32 | UInt64(scalar)
        let slot = Int((packedKey ^ (packedKey >> 11)) & UInt64(Self.shapedDirectCacheMask))
        if shapedDirectCache[slot].key == packedKey { return shapedDirectCache[slot].info }
        let key = GlyphKey(scalar: scalar, style: style)
        if let cached = shapedPage.cache[key] ?? colorPage.cache[key] {
            shapedDirectCache[slot] = ShapedCacheSlot(key: packedKey, info: cached)
            return cached
        }
        guard let scalarValue = Unicode.Scalar(scalar), takeShapingAllowance() else { return nil }
        shapingHits += 1
        return charged {
            let shaped = directShapeBMP(scalar, style: style) ?? shape(String(Character(scalarValue)), style: style)
            let page = cachePage(for: shaped.runs)
            prepareCache(page)
            var info = rasterize(shaped.runs, style: style, page: shapedPage)
            if shaped.runs.isEmpty, shaped.sawNotdef { info.isMissing = true }
            page.cache[key] = info
            shapedDirectCache[slot] = ShapedCacheSlot(key: packedKey, info: info)
            return info
        }
    }

    /// Shapes the whole cluster as one string, so ZWJ sequences and combining
    /// marks come out as the font defines them.
    func glyph(forCluster scalars: [UInt32], style: Style) -> GlyphInfo? {
        guard scalars.count <= GraphemeTable.maximumClusterScalars else { return nil }
        let key = ClusterKey(scalars: scalars, style: style)
        if let cached = shapedPage.clusterCache[key] ?? colorPage.clusterCache[key] { return cached }
        // Validated before the budget, built after it: a deferred cluster
        // allocates nothing.
        guard !scalars.isEmpty, scalars.allSatisfy({ Unicode.Scalar($0) != nil }),
            takeShapingAllowance()
        else { return nil }
        var view = String.UnicodeScalarView()
        for scalar in scalars { view.append(Unicode.Scalar(scalar)!) }
        shapingHits += 1
        return charged {
            let shaped = shape(String(view), style: style)
            let page = cachePage(for: shaped.runs)
            prepareCache(page)
            var info = rasterize(shaped.runs, style: style, page: shapedPage)
            if shaped.runs.isEmpty, shaped.sawNotdef { info.isMissing = true }
            page.clusterCache[key] = info
            return info
        }
    }

    /// Inkless/notdef results consume no shelf space, so also bound keys.
    private func prepareCache(_ page: AtlasPage) {
        if page.cache.count + page.clusterCache.count >= 4096 { evict(page) }
    }

    private func cachePage(for runs: [ShapedRun]) -> AtlasPage {
        runs.contains(where: { $0.isColor }) ? colorPage : shapedPage
    }
}
