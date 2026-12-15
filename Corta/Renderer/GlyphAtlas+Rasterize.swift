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
import CoreText
import Metal
import simd

/// Shaping a run with Core Text and rasterising it into a page.
nonisolated extension GlyphAtlas {
    /// One shaped string as a flat list of runs, each with the font Core Text
    /// resolved (possibly a fallback).
    ///
    /// `.notdef` glyphs are dropped (ZWJ can surface as one); `sawNotdef`
    /// reports that every glyph was `.notdef`, so the caller draws a
    /// placeholder.
    func shape(_ string: String, style: Style)
        -> (runs: [ShapedRun], sawNotdef: Bool)
    {
        #if DEBUG
            // The app shapes on the main thread only (see `GlyphAtlas`);
            // a test that did not once crashed Core Text (#582).
            dispatchPrecondition(condition: .onQueue(.main))
        #endif
        let requested = requestedFont(for: string, style: style)
        return Self.shape(string, requested: requested, options: options, fallbackHits: &fallbackHits)
    }

    /// The settings sample uses the same fallback and emoji rules without a Metal atlas.
    static func shape(_ string: String, requested: CTFont, options: TextOptions, fallbackHits: inout Int)
        -> (runs: [ShapedRun], sawNotdef: Bool)
    {
        var sawNotdef = false
        // Use the typed Foundation key instead of bridging a CFString-keyed
        // Swift dictionary (the historical nil-attribute exception site).
        let attributed = NSAttributedString(string: string, attributes: [.font: requested])
        let line = CTLineCreateWithAttributedString(attributed)
        guard let glyphRuns = CTLineGetGlyphRuns(line) as? [CTRun] else { return ([], false) }
        let utf16 = Array(string.utf16)
        var runs: [ShapedRun] = []
        for run in glyphRuns {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var runFont = Self.font(of: run, requested: requested)
            let isFallback = !CFEqual(runFont, requested)
            if isFallback { fallbackHits += 1 }
            // Bitmap fonts draw nothing through `CTFontDrawGlyphs`.
            var isColor = CTFontGetSymbolicTraits(runFont).contains(.traitColorGlyphs)
                || (CTFontCopyPostScriptName(runFont) as String).hasPrefix("AppleColorEmoji")
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let range = CTRunGetStringRange(run)
            let characters = Array(utf16[range.location..<(range.location + range.length)])
            // `font-fallback = false`: only the primary draws. A cluster it
            // cannot draw whole is the missing-glyph box, never a part of one.
            if isFallback, !options.fallback { return ([], true) }
            if isColor, options.monochromeEmoji,
                let mono = Self.monochrome(characters, size: CTFontGetSize(requested), primary: requested)
            {
                runFont = mono.font
                glyphs = [mono.glyph]
                positions = [.zero]
                isColor = false
            }
            if isFallback, !isColor {
                Self.settleFallback(
                    &runFont, glyphs: &glyphs, positions: &positions, characters: characters, under: requested)
            }
            let kept = zip(glyphs, positions).filter { $0.0 != 0 }
            if kept.isEmpty, glyphs.contains(0) { sawNotdef = true }
            guard !kept.isEmpty else { continue }
            runs.append(ShapedRun(
                glyphs: kept.map(\.0), positions: kept.map(\.1), font: runFont, isColor: isColor,
                ctRun: isColor ? run : nil, ctLine: isColor ? line : nil))
        }
        return (runs, sawNotdef)
    }

    /// The font Core Text resolved for `run`, or `requested` without one. A
    /// cast to a CF type is never checked (`as?` always succeeds), so the
    /// type ID is what proves the attribute is a font.
    private static func font(of run: CTRun, requested: CTFont) -> CTFont {
        let attributes = CTRunGetAttributes(run) as? [CFString: Any]
        guard let value = attributes?[kCTFontAttributeName], CFGetTypeID(value as CFTypeRef) == CTFontGetTypeID()
        else { return requested }
        return unsafeDowncast(value as CFTypeRef, to: CTFont.self)
    }

    /// An outline fallback run set beside the primary's text: a bold face
    /// swapped for its regular one (`unbolded`), and a standalone symbol
    /// centred on the primary's axis (`centre`).
    private static func settleFallback(
        _ font: inout CTFont, glyphs: inout [CGGlyph], positions: inout [CGPoint], characters: [UniChar],
        under requested: CTFont
    ) {
        if let lighter = unbolded(font, under: requested, characters: characters, glyphCount: glyphs.count) {
            font = lighter.font
            glyphs = lighter.glyphs
        }
        if isStandaloneSymbol(characters) {
            centre(&positions, glyphs: glyphs, of: font, on: requested)
        }
    }

    /// The style's face, with kana or Hangul's own face leading the cascade
    /// when the text starts with one: Japanese kana read as Japanese in a
    /// Chinese locale too.
    private func requestedFont(for string: String, style: Style) -> CTFont {
        let index = Int(style.rawValue)
        guard let first = string.unicodeScalars.first?.value else { return fonts[index] }
        return Self.requestedFont(for: first, base: fonts[index], kana: kanaFonts[index], hangul: hangulFonts[index])
    }

    static func requestedFont(for first: UInt32, base: CTFont, kana: CTFont, hangul: CTFont) -> CTFont {
        switch first {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return kana
        case 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xAC00...0xD7FF: return hangul
        default: return base
        }
    }

    /// Text faces, in order, that draw an emoji as a single outline glyph
    /// for `emoji-rendering = monochrome`. The primary first, so a family
    /// with its own symbols keeps them.
    private static let monochromeFaces = ["AppleSymbols", "Menlo-Regular", ".AppleSystemUIFont"]

    /// One scalar, its presentation selector dropped, as an outline glyph,
    /// or nil, and the emoji keeps its colour: "when supported".
    static func monochrome(_ characters: [UniChar], size: CGFloat, primary: CTFont) -> (font: CTFont, glyph: CGGlyph)? {
        var units = characters.filter { $0 != 0xFE0F && $0 != 0xFE0E }
        guard units.count == 1 || (units.count == 2 && UTF16.isLeadSurrogate(units[0])) else { return nil }
        let faces = [primary] + monochromeFaces.map { CTFontCreateWithName($0 as CFString, size, nil) }
        for face in faces where !CTFontGetSymbolicTraits(face).contains(.traitColorGlyphs) {
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            if CTFontGetGlyphsForCharacters(face, &units, &glyphs, units.count), glyphs[0] != 0 {
                return (face, glyphs[0])
            }
        }
        return nil
    }

    /// Core Text's own fallback can answer a primary that is not bold with
    /// Bold faces — SF Mono Medium got Menlo Bold for `❯` and Lucida Grande
    /// Bold for `⎇` — so a prompt's symbols drew heavier than its letters.
    /// A fallback that is bold under a primary that is not is swapped for
    /// its family's regular face, when that face has every character. BMP
    /// only: one UTF-16 unit per glyph keeps the glyph lookup one to one.
    static func unbolded(
        _ font: CTFont, under requested: CTFont, characters: [UniChar], glyphCount: Int
    ) -> (font: CTFont, glyphs: [CGGlyph])? {
        guard CTFontGetSymbolicTraits(font).contains(.traitBold),
            !CTFontGetSymbolicTraits(requested).contains(.traitBold),
            characters.count == glyphCount,
            !characters.contains(where: { UTF16.isLeadSurrogate($0) || UTF16.isTrailSurrogate($0) })
        else { return nil }
        let lighter = lighter(than: font)
        guard !CTFontGetSymbolicTraits(lighter).contains(.traitBold) else { return nil }
        var characters = characters
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(lighter, &characters, &glyphs, characters.count),
            !glyphs.contains(0)
        else { return nil }
        return (lighter, glyphs)
    }

    /// The family's face without bold, at the same size, italic and shear.
    /// Not `CTFontCreateCopyWithSymbolicTraits`: a fallback run's font still
    /// carries the primary's descriptor, so dropping bold from Menlo Bold
    /// answered SF Mono Regular, which has no `❯`.
    static func lighter(than font: CTFont) -> CTFont {
        let italic = CTFontGetSymbolicTraits(font).intersection(.traitItalic)
        let descriptor = CTFontDescriptorCreateWithAttributes(
            [
                kCTFontFamilyNameAttribute: CTFontCopyFamilyName(font),
                kCTFontTraitsAttribute: [kCTFontSymbolicTrait: italic.rawValue],
            ] as CFDictionary)
        var matrix = CTFontGetMatrix(font)
        return CTFontCreateWithFontDescriptor(descriptor, CTFontGetSize(font), &matrix)
    }

    /// Arrows, technical symbols, geometric shapes, miscellaneous symbols and
    /// dingbats: marks that stand on their own beside text. Not box drawing
    /// or blocks (drawn by `BoxDrawing`), braille (a graph's dots sit where
    /// the font puts them) or the private use area (Powerline and Nerd Font
    /// icons are drawn to the cell). Nor pieces whose height is their
    /// meaning: integral and bracket pieces, which join across rows; the
    /// scan lines ncurses draws for `ACS_S1`–`ACS_S9`; top and bottom
    /// brackets; quarter arcs, half circles and corner triangles, which
    /// meet the cell's edges.
    static func isStandaloneSymbol(_ characters: [UniChar]) -> Bool {
        !characters.isEmpty && characters.allSatisfy { unit in
            switch unit {
            case 0x2320...0x2321, 0x239B...0x23BD, 0x23DC...0x23E1,
                0x25DC...0x25E5, 0x25F8...0x25FA, 0x25FF:
                false
            case 0x2190...0x21FF, 0x2300...0x23FF, 0x25A0...0x25FF, 0x2600...0x27BF,
                0x27F0...0x27FF, 0x2900...0x297F, 0x2B00...0x2BFF:
                true
            default: false
            }
        }
    }

    /// Moves a fallback symbol's ink to half the primary's cap height, where
    /// SF Mono centres its own (`●` and `→` sit within a unit of it). Each
    /// font places its symbols on its own axis: Menlo's `❯` sat 0.07 em
    /// below SF Mono's `~` beside it.
    static func centre(_ positions: inout [CGPoint], glyphs: [CGGlyph], of font: CTFont, on requested: CTFont) {
        var glyphs = glyphs
        var rects = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyphs, &rects, glyphs.count)
        let ink = zip(rects, positions).reduce(CGRect.null) { $0.union($1.0.offsetBy(dx: $1.1.x, dy: $1.1.y)) }
        guard !ink.isNull, !ink.isEmpty else { return }
        let shift = CTFontGetCapHeight(requested) / 2 - ink.midY
        for index in positions.indices { positions[index].y += shift }
    }

    /// Rasterises runs into `page`, caching inkless results too. A color run
    /// goes to `colorPage` instead (`rasterizeColor`).
    func rasterize(_ runs: [ShapedRun], style: Style, page: AtlasPage) -> GlyphInfo {
        if runs.contains(where: \.isColor) {
            return rasterizeColor(runs)
        }
        // No real bold face: stroke as well as fill, a twentieth of an em at
        // each side, so `SGR 1` still reads bold (`TerminalFont.variant`).
        let strokeWidth: CGFloat =
            isSyntheticBold[Int(style.rawValue)]
            ? CTFontGetSize(fonts[Int(style.rawValue)]) * 0.04
            : 0
        let bounds = runs.reduce(CGRect.null) { $0.union(Self.outlineBounds(of: $1)) }
        guard !bounds.isNull, !bounds.isEmpty else {
            return GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero)
        }
        // Pad by a texel against bleed, plus half the synthetic stroke.
        let pad = CGFloat(Self.bitmapPadding) + strokeWidth / 2
        let bbox = bounds.insetBy(dx: -pad, dy: -pad)
        guard bbox.width.isFinite, bbox.height.isFinite,
            bbox.width > 0, bbox.height > 0,
            bbox.width.rounded(.up) <= CGFloat(atlasPixelSize),
            bbox.height.rounded(.up) <= CGFloat(atlasPixelSize - 1)
        else { return GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero, isMissing: true) }
        let width = max(1, Int(bbox.width.rounded(.up)))
        let height = max(1, Int(bbox.height.rounded(.up)))
        guard let origin = allocate(width: width, height: height, in: page),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero) }
        Self.drawOutlines(runs, in: context, from: bbox.origin, strokeWidth: strokeWidth)

        guard let data = context.data else {
            return GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero)
        }
        guard ensureHeight(.grayscale, required: origin.y + height) else {
            // The one eviction path, so the page's rectangle indices return too.
            evict(page)
            return GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero, isMissing: true)
        }
        texture.replace(
            region: MTLRegionMake2D(origin.x, origin.y, width, height),
            mipmapLevel: 0, withBytes: data, bytesPerRow: width)

        return placed(at: origin, width: width, height: height, bearing: bbox.origin, in: page)
    }

    /// The color half of `rasterize`, into `colorPage`.
    ///
    /// `CTRunDraw` is the only Core Text call that draws bitmaps, and
    /// `CTRunGetImageBounds` knows their real extent; the text position is set
    /// to `-bbox.origin`. The glyph is drawn scaled so its image, padding
    /// included, fits `colorBox` exactly, and the renderer draws the bitmap
    /// texel for texel. Drawn at the text size and scaled on the GPU instead,
    /// a bitmap emoji came out smaller than its two cells and soft. For a
    /// bitmap emoji the image bounds are the whole design square, so a small
    /// design (🔸) keeps its size against a large one (🔶). Scaling the
    /// context lets Core Text pick the strike for the size drawn. A grayscale run in a mixed cluster draws by outline
    /// in white. Texels upload premultiplied, matching the color pipeline's
    /// blend (`sourceRGB = .one`).
    private func rasterizeColor(_ runs: [ShapedRun]) -> GlyphInfo {
        let empty = GlyphInfo(uvRect: .zero, size: .zero, bearing: .zero, isColor: true)
        // A bitmap's real extent; length 0 means the whole run.
        let bounds = runs.reduce(CGRect.null) { bounds, run in
            bounds.union(
                run.ctRun.map { CTRunGetImageBounds($0, nil, CFRange(location: 0, length: 0)) }
                    ?? Self.outlineBounds(of: run))
        }
        guard !bounds.isNull, !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return empty }
        let pad = CGFloat(Self.bitmapPadding)
        let fill = min(
            (colorBox.width - 2 * pad) / bounds.width,
            (colorBox.height - 2 * pad) / bounds.height)
        guard fill.isFinite, fill > 0 else { return empty }
        let scaled = CGRect(
            x: bounds.minX * fill, y: bounds.minY * fill,
            width: bounds.width * fill, height: bounds.height * fill)
        let bbox = scaled.insetBy(dx: -pad, dy: -pad)
        guard bbox.width.isFinite, bbox.height.isFinite,
            bbox.width.rounded(.up) <= CGFloat(atlasPixelSize),
            bbox.height.rounded(.up) <= CGFloat(atlasPixelSize) else { return empty }
        let width = max(1, Int(bbox.width.rounded(.up)))
        let height = max(1, Int(bbox.height.rounded(.up)))
        guard width <= atlasPixelSize, height <= atlasPixelSize else { return empty }
        guard let origin = allocate(width: width, height: height, in: colorPage),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return empty }
        Self.drawColorRuns(runs, in: context, from: bbox.origin, scale: fill)

        guard let data = context.data else { return empty }
        guard ensureHeight(.color, required: origin.y + height) else {
            evict(colorPage)
            return empty
        }
        colorTexture.replace(
            region: MTLRegionMake2D(origin.x, origin.y, width, height),
            mipmapLevel: 0, withBytes: data, bytesPerRow: width * 4)

        return placed(at: origin, width: width, height: height, bearing: bbox.origin, in: colorPage, isColor: true)
    }

    /// White outlines into a grayscale context whose bottom-left is
    /// `origin`; a synthetic bold strokes as well as fills.
    ///
    /// No CTM flip: the context's top-down buffer and y-up coordinates cancel,
    /// and the shader maps quad (0,0) to the region's top row. A flip drew
    /// every glyph upside down.
    private static func drawOutlines(
        _ runs: [ShapedRun], in context: CGContext, from origin: CGPoint, strokeWidth: CGFloat
    ) {
        prepareForText(context)
        context.setFillColor(gray: 1, alpha: 1)
        if strokeWidth > 0 {
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(strokeWidth)
            context.setTextDrawingMode(.fillStroke)
        }
        for run in runs {
            var glyphs = run.glyphs
            var positions = run.positions.map {
                CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)
            }
            CTFontDrawGlyphs(run.font, &glyphs, &positions, glyphs.count, context)
        }
    }

    /// Bitmap runs by `CTRunDraw`, and any outline run in the cluster in
    /// white, into an RGB context whose bottom-left is `origin`, scaled by
    /// `scale`. No CTM flip, as in the grayscale path. Positions are in the
    /// unscaled space the scale maps onto the bitmap.
    private static func drawColorRuns(
        _ runs: [ShapedRun], in context: CGContext, from origin: CGPoint, scale: CGFloat
    ) {
        prepareForText(context)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.scaleBy(x: scale, y: scale)
        let offset = CGPoint(x: origin.x / scale, y: origin.y / scale)
        for run in runs {
            if let ctRun = run.ctRun {
                context.textPosition = CGPoint(x: -offset.x, y: -offset.y)
                CTRunDraw(ctRun, context, CFRange(location: 0, length: 0))
            } else {
                var glyphs = run.glyphs
                var positions = run.positions.map {
                    CGPoint(x: $0.x - offset.x, y: $0.y - offset.y)
                }
                CTFontDrawGlyphs(run.font, &glyphs, &positions, glyphs.count, context)
            }
        }
    }

    /// Where an outline run's glyphs draw, from the pen origin: a cluster's
    /// glyphs don't share an origin.
    static func outlineBounds(of run: ShapedRun) -> CGRect {
        var glyphs = run.glyphs
        var rects = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(run.font, .horizontal, &glyphs, &rects, glyphs.count)
        return zip(rects, run.positions).reduce(CGRect.null) { bounds, glyph in
            bounds.union(glyph.0.offsetBy(dx: glyph.1.x, dy: glyph.1.y))
        }
    }

    /// Room on `page`; a full page is reset and asked once more.
    private func allocate(width: Int, height: Int, in page: AtlasPage) -> (x: Int, y: Int)? {
        if let origin = page.allocate(width: width, height: height) { return origin }
        evict(page)
        return page.allocate(width: width, height: height)
    }

    private static func prepareForText(_ context: CGContext) {
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(false)  // no subpixel AA since Mojave
    }

    /// The glyph's entry once its texels are uploaded at `origin`.
    private func placed(
        at origin: (x: Int, y: Int), width: Int, height: Int, bearing: CGPoint, in page: AtlasPage,
        isColor: Bool = false
    ) -> GlyphInfo {
        GlyphInfo(
            uvRect: SIMD4<Float>(
                Float(origin.x) / Float(atlasPixelSize), Float(origin.y) / Float(atlasPixelSize),
                Float(width) / Float(atlasPixelSize), Float(height) / Float(atlasPixelSize)),
            atlasIndex: rectangleIndex(page: page, x: origin.x, y: origin.y, width: width, height: height),
            size: SIMD2<Float>(Float(width), Float(height)),
            bearing: SIMD2<Float>(Float(bearing.x), Float(bearing.y)),
            isColor: isColor)
    }
}
