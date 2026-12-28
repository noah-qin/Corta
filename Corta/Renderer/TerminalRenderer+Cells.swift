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
import simd

/// One row's cells as quad instances: colours, rules, block geometry and glyphs.
nonisolated extension TerminalRenderer {
    /// The per-cell loop, for damaged rows only. A wide glyph is scaled to fit
    /// its two-cell box — the CJK fallback font is never exactly two advances
    /// wide; a side-table cluster is shaped as one run into the same box.
    ///
    /// Three outputs, one per pipeline, appended to in place: the row cache
    /// passes its stored arrays and splices them per row by key path, so
    /// bundling them into one value would move every hot-path access.
    func appendRowInstances(  // swiftlint:disable:this function_parameter_count
        line: Line, row: Int, graphemes: GraphemeTable,
        background: inout ContiguousArray<QuadInstance>, glyphs: inout ContiguousArray<QuadInstance>,
        colorGlyphs: inout ContiguousArray<QuadInstance>
    ) {
        // Once per row: the property retains the ANSI array on every touch.
        let paint = RowPaint(
            cell: SIMD2<Float>(Float(metricsValue.cellWidth), Float(metricsValue.cellHeight)),
            palette: framePalette, overrides: indexedOverrides, underlineColors: frameUnderlineColors,
            selectionForeground: frameSelectionForeground,
            cursorText: frameDynamicColors?.cursorText ?? .default)
        let cell = paint.cell
        let cursor = blockCursorColumns(in: line, row: row, cell: cell, palette: paint.palette, into: &background)
        let selected = frameSelectedColumns.indices.contains(row) ? frameSelectedColumns[row] : 0..<0
        rowDecorations.removeAll(keepingCapacity: true)
        var bgRun = BackgroundRun(rowY: Float(row) * cell.y, cell: cell)
        var colors = CellColors()
        let start = cursor.isEmpty && selected.isEmpty
            ? appendPlainPrefix(line, row: row, paint: paint, glyphs: &glyphs) : 0
        for column in start..<line.count {
            let current = line[column]
            let attributes = current.attributes
            let underCursor = cursor.contains(column)
            colors.update(for: current, underCursor: underCursor, selected: selected.contains(column), paint: paint)
            let origin = SIMD2<Float>(Float(column) * cell.x, bgRun.rowY)
            let reversed = attributes.contains(.reverse)
            let hasBg = underCursor || !(reversed ? current.foreground : current.background).isDefault || reversed
            bgRun.step(column: column, hasFill: hasBg, color: colors.packedBackground, into: &background)
            appendRules(for: current, at: origin, color: colors.foreground, paint: paint, into: &rowDecorations)
            guard !attributes.contains(.invisible), !attributes.contains(.wideSpacer) else { continue }
            if appendGeometry(for: current, at: origin, cell: cell, colors: colors, into: &rowDecorations) {
                continue
            }
            guard let info = cellGlyph(for: current, graphemes: graphemes) else { continue }
            let isWide = attributes.contains(.wide)
            // No font covers it: a hollow box, not a silent gap.
            if info.isMissing {
                appendMissingGlyphBox(
                    at: origin, cellWidth: cell.x * (isWide ? 2 : 1), cellHeight: cell.y,
                    color: colors.foreground, into: &rowDecorations)
                continue
            }
            guard info.size != .zero else { continue }
            let instance = placed(info, at: origin, cell: cell, wide: isWide, rgba: colors.packedForeground)
            // Color glyphs go to the color pass; coverage would flatten them.
            if info.isColor { colorGlyphs.append(instance) } else { glyphs.append(instance) }
        }
        bgRun.flush(at: line.count, into: &background)
        if !rowDecorations.isEmpty { background.append(contentsOf: rowDecorations) }
    }

    private struct BackgroundRun {
        let rowY: Float
        let cell: SIMD2<Float>
        var start = -1
        var color: UInt32 = 0

        @inline(__always)
        mutating func step(
            column: Int, hasFill: Bool, color nextColor: UInt32,
            into background: inout ContiguousArray<QuadInstance>
        ) {
            guard hasFill else {
                flush(at: column, into: &background)
                return
            }
            if start >= 0, nextColor == color { return }
            flush(at: column, into: &background)
            start = column
            color = nextColor
        }

        @inline(__always)
        mutating func flush(at endColumn: Int, into background: inout ContiguousArray<QuadInstance>) {
            guard start >= 0 else { return }
            background.append(
                QuadInstance(
                    origin: SIMD2<Float>(Float(start) * cell.x, rowY),
                    size: SIMD2<Float>(Float(endColumn - start) * cell.x, cell.y),
                    rgba: color))
            start = -1
        }
    }

    /// Logs, builds and redraws often fill most of a row with regular
    /// ASCII. Stop before the first cell needing shaping, decoration or
    /// an atlas fill and let the full path continue from that exact cell.
    private func appendPlainPrefix(
        _ line: Line, row: Int, paint: RowPaint, glyphs: inout ContiguousArray<QuadInstance>
    ) -> Int {
        let cell = paint.cell
        let y = Float(row) * cell.y
        var lastColor: UInt32 = .max
        var packed: UInt32 = 0
        let cells = line.cells
        let table = glyphAtlas.asciiTable
        for column in cells.indices {
            guard let plain = cells[column].plainASCII else { return column }
            if plain.scalar == 0x20 { continue }
            guard let info = table[Int(plain.scalar)], !info.isMissing,
                !info.isColor, info.size != .zero else { return column }
            if plain.foreground.rawValue != lastColor {
                lastColor = plain.foreground.rawValue
                packed = QuadInstance.packColor(
                    paint.palette.resolveForeground(plain.foreground, indexedOverrides: paint.overrides))
            }
            let origin = SIMD2<Float>(Float(column) * cell.x, y)
            glyphs.append(placed(info, at: origin, cell: cell, wide: false, rgba: packed))
        }
        return line.count
    }

    /// What every cell of one row is coloured from, read once per row.
    private struct RowPaint {
        let cell: SIMD2<Float>
        let palette: Theme.Variant
        let overrides: IndexedColorOverrides
        let underlineColors: UnderlineColorTable
        /// The program's colour for selected text, or default.
        let selectionForeground: Color
        /// OSC 12's text-under-cursor colour, or default.
        let cursorText: Color
    }

    /// The colours a cell draws with. Raw roles, colour rendition bits and
    /// cursor coverage fully determine both, so they are resolved again only
    /// when those change: two integer words compared per cell instead of
    /// eight Float lanes.
    private struct CellColors {
        private var key = SIMD2<UInt64>(repeating: .max)
        private(set) var foreground = SIMD4<Float>.zero
        private(set) var background = SIMD4<Float>.zero
        private(set) var packedForeground: UInt32 = 0
        private(set) var packedBackground: UInt32 = 0

        @inline(__always)
        mutating func update(for cell: Cell, underCursor: Bool, selected: Bool, paint: RowPaint) {
            let attributes = cell.attributes
            let selectionColor = selected ? paint.selectionForeground : .default
            let key = SIMD2<UInt64>(
                UInt64(cell.foreground.rawValue) << 32 | UInt64(cell.background.rawValue),
                UInt64(selectionColor.rawValue) << 32
                    | UInt64(attributes.rawValue & TerminalRenderer.colorAttributeMask) << 1 | (underCursor ? 1 : 0))
            guard key != self.key else { return }
            self.key = key
            // Resolve roles before reversing: the two default roles differ.
            let resolvedFg = paint.palette.resolveForeground(cell.foreground, indexedOverrides: paint.overrides)
            let resolvedBg = paint.palette.resolveBackground(cell.background, indexedOverrides: paint.overrides)
            let reversed = attributes.contains(.reverse)
            foreground = reversed ? resolvedBg : resolvedFg
            background = reversed ? resolvedFg : resolvedBg
            if attributes.contains(.dim) { foreground.w *= TerminalRenderer.dimAlpha }
            if !selectionColor.isDefault {
                foreground = paint.palette.resolveForeground(selectionColor, indexedOverrides: paint.overrides)
            }
            if underCursor {
                foreground = paint.cursorText.components.map {
                    SIMD4<Float>(Float($0.red) / 255, Float($0.green) / 255, Float($0.blue) / 255, 1)
                } ?? paint.palette.background
                background = paint.palette.cursor
            }
            packedForeground = QuadInstance.packColor(foreground)
            packedBackground = QuadInstance.packColor(background)
        }
    }

    /// The block cursor's columns in this row — two under a wide character,
    /// so the whole glyph inverts — or an empty range. Past the line's
    /// stored cells there is no character to invert: one cursor-coloured
    /// cell, appended here.
    @inline(__always)
    private func blockCursorColumns(
        in line: Line, row: Int, cell: SIMD2<Float>, palette: Theme.Variant,
        into background: inout ContiguousArray<QuadInstance>
    ) -> Range<Int> {
        guard let blockCursor, blockCursor.row == row else { return 0..<0 }
        guard blockCursor.column < line.count else {
            background.append(
                QuadInstance(
                    origin: .init(Float(blockCursor.column) * cell.x, Float(row) * cell.y),
                    size: cell, color: palette.cursor))
            return 0..<0
        }
        var start = blockCursor.column
        var end = start + 1
        let attributes = line[start].attributes
        if attributes.contains(.wide) {
            end += 1
        } else if attributes.contains(.wideSpacer), start > 0 {
            // On the right half (a CUP or one BS can land there).
            start -= 1
        }
        return start..<end
    }

    /// Underline and strikethrough: rules, not glyphs. An OSC 8 link is
    /// always underlined — `ls --hyperlink` sets no rendition. A spacer
    /// draws them too, so they span a wide character.
    @inline(__always)
    private func appendRules(
        for cell: Cell, at origin: SIMD2<Float>, color: SIMD4<Float>, paint: RowPaint,
        into background: inout ContiguousArray<QuadInstance>
    ) {
        let attributes = cell.attributes
        let size = paint.cell
        // One test for the group, the common case.
        guard !attributes.isDisjoint(with: Self.ruleAttributes) || !cell.hyperlink.isNone,
            !attributes.contains(.invisible)
        else { return }
        let underlineColor = cell.underlineColorID == 0 ? color :
            paint.underlineColors.color(for: cell.underlineColorID).map {
                paint.palette.resolveForeground($0, indexedOverrides: paint.overrides)
            } ?? color
        let baseline = Float(metricsValue.baselineOffset)
        let thickness = max(1, Float(scaleValue).rounded(.down))
        if attributes.contains(.curlyUnderline) {
            appendWave(at: origin, color: underlineColor, into: &background)
        } else if attributes.contains(.underline) || !cell.hyperlink.isNone {
            // Below the cell's bottom edge would draw on the next row, so a
            // double rule short of room moves its first rule up, not its
            // second one down.
            var first = min(baseline + thickness, size.y - thickness)
            if attributes.contains(.doubleUnderline) {
                let second = min(first + thickness * 2, size.y - thickness)
                first = max(0, min(first, second - thickness * 2))
                background.append(
                    QuadInstance(
                        origin: .init(origin.x, origin.y + second),
                        size: .init(size.x, thickness), color: underlineColor))
            }
            background.append(
                QuadInstance(
                    origin: .init(origin.x, origin.y + first),
                    size: .init(size.x, thickness), color: underlineColor))
        }
        if attributes.contains(.strikethrough) {
            background.append(
                QuadInstance(
                    // Roughly mid x-height; the real metric is per font.
                    origin: .init(origin.x, origin.y + baseline * 0.7),
                    size: .init(size.x, thickness), color: color))
        }
    }

    /// The cached wave at `origin`. Out of line, so the cell loop never
    /// touches the array (a per-cell read that retained one cost the M6
    /// render work 1.8 ms, D17); only a curly cell calls it.
    @inline(never)
    private func appendWave(
        at origin: SIMD2<Float>, color: SIMD4<Float>, into background: inout ContiguousArray<QuadInstance>
    ) {
        for piece in curlyWave {
            background.append(
                QuadInstance(
                    origin: .init(origin.x + piece.x, origin.y + piece.y),
                    size: .init(piece.z, piece.w), color: color))
        }
    }

    /// A curly underline (`SGR 4:3`): one period of a sine per cell, so
    /// neighbouring cells join, drawn as thin columns a stroke wide, as
    /// (x, y, width, height) from the cell's origin. Each column spans the
    /// step to the next, so a steep stretch has no gaps.
    static func curlyWave(for metrics: CellMetrics, scale: CGFloat) -> ContiguousArray<SIMD4<Float>> {
        let size = SIMD2<Float>(Float(metrics.cellWidth), Float(metrics.cellHeight))
        let thickness = max(1, Float(scale).rounded(.down))
        guard size.x > 0 else { return [] }
        let amplitude = max(thickness, (size.y * 0.06).rounded())
        // Kept inside the cell: below its bottom is the next row's.
        let centre = min(Float(metrics.baselineOffset) + thickness + amplitude, size.y - amplitude - thickness)
        var pieces = ContiguousArray<SIMD4<Float>>()
        var x: Float = 0
        while x < size.x {
            let width = min(thickness, size.x - x)
            let y0 = centre + amplitude * sin(2 * .pi * x / size.x)
            let y1 = centre + amplitude * sin(2 * .pi * (x + width) / size.x)
            let low = min(y0, y1).rounded(.down)
            let high = max(y0, y1).rounded(.up)
            pieces.append(SIMD4(x, low, width, max(thickness, high - low + thickness)))
            x += thickness
        }
        return pieces
    }

    /// Box drawing, block elements and Powerline separators as geometry, not
    /// glyphs: glyphs fall short of the snapped cell and leave gaps
    /// (`BlockElements`, `Powerline`). False for any other scalar.
    ///
    /// A wide one (`ambiguous-width = wide`) spans both its cells, as CJK
    /// terminals draw it; the width is widened only here, off the common path.
    @inline(__always)
    private func appendGeometry(
        for source: Cell, at origin: SIMD2<Float>, cell narrow: SIMD2<Float>, colors: CellColors,
        into background: inout ContiguousArray<QuadInstance>
    ) -> Bool {
        let scalar = source.scalar
        guard scalar >= 0x2500 else { return false }
        let wide = source.attributes.contains(.wide)
        let textColor = colors.foreground
        if scalar >= 0x2500, scalar <= 0x257F {
            let cell = wide ? SIMD2<Float>(narrow.x * 2, narrow.y) : narrow
            guard let pieces = BoxDrawing.pieces(for: scalar, width: cell.x, height: cell.y, scale: Float(scaleValue))
            else { return false }
            // Stroke arms overlap at junctions. Resolve faint text over its
            // cell background once, so overlap cannot brighten it.
            let cellBackground = colors.background
            let stroke = SIMD4<Float>(
                textColor.x * textColor.w + cellBackground.x * (1 - textColor.w),
                textColor.y * textColor.w + cellBackground.y * (1 - textColor.w),
                textColor.z * textColor.w + cellBackground.z * (1 - textColor.w), 1)
            for piece in pieces {
                background.append(QuadInstance(
                    origin: .init(origin.x + piece.x, origin.y + piece.y),
                    size: .init(piece.z, piece.w), color: stroke))
            }
            return true
        }
        if scalar >= 0xE0B0, scalar <= 0xE0BF {
            let cell = wide ? SIMD2<Float>(narrow.x * 2, narrow.y) : narrow
            guard let pieces = Powerline.pieces(
                for: scalar, width: cell.x, height: cell.y, scale: Float(scaleValue))
            else { return false }
            for piece in pieces {
                background.append(QuadInstance(
                    origin: .init(origin.x + piece.x, origin.y + piece.y),
                    size: .init(piece.z, piece.w), color: textColor))
            }
            return true
        }
        guard let pieces = BlockElements.pieces(for: scalar) else { return false }
        let cell = wide ? SIMD2<Float>(narrow.x * 2, narrow.y) : narrow
        for piece in pieces {
            background.append(
                QuadInstance(
                    origin: .init(origin.x + piece.rect.x * cell.x, origin.y + piece.rect.y * cell.y),
                    size: .init(piece.rect.z * cell.x, piece.rect.w * cell.y),
                    color: .init(textColor.x, textColor.y, textColor.z, textColor.w * piece.alpha)))
        }
        return true
    }

    @inline(__always)
    private static func style(of attributes: CellAttributes) -> GlyphAtlas.Style {
        GlyphAtlas.Style(bold: attributes.contains(.bold), italic: attributes.contains(.italic))
    }

    /// The atlas entry a cell draws, or `nil` for a blank one. The common
    /// case stays in the cell loop: an index into the ASCII table.
    @inline(__always)
    private func cellGlyph(for cell: Cell, graphemes: GraphemeTable) -> GlyphAtlas.GlyphInfo? {
        guard cell.grapheme.isNone, cell.scalar < 0x80 else { return glyph(for: cell, graphemes: graphemes) }
        guard cell.scalar != 0x20 else { return nil }
        return glyphAtlas.glyph(forASCII: cell.scalar, style: Self.style(of: cell.attributes))
    }

    /// The atlas entry a cell outside the ASCII fast path draws, or `nil`
    /// for a blank cell or one the atlas cannot hold this frame.
    private func glyph(for cell: Cell, graphemes: GraphemeTable) -> GlyphAtlas.GlyphInfo? {
        let style = Self.style(of: cell.attributes)
        // Even on a space base: a combining mark can attach to one.
        if !cell.grapheme.isNone, let scalars = graphemes.scalars(for: cell.grapheme) {
            return glyphAtlas.glyph(forCluster: scalars, style: style)
        }
        guard cell.scalar != 0x20, let scalar = Unicode.Scalar(cell.scalar) else { return nil }
        return scalar.isASCII
            ? glyphAtlas.glyph(forASCII: cell.scalar, style: style)
            : glyphAtlas.glyph(shaping: cell.scalar, style: style)
    }

    /// A glyph's quad, its ink fitted to the cell box.
    @inline(__always)
    private func placed(
        _ info: GlyphAtlas.GlyphInfo, at origin: SIMD2<Float>, cell: SIMD2<Float>, wide: Bool, rgba: UInt32
    ) -> QuadInstance {
        let baseline = Float(metricsValue.baselineOffset)
        var glyphOrigin = SIMD2<Float>(
            origin.x + info.bearing.x,
            origin.y + baseline - info.bearing.y - info.size.y
        )
        var glyphSize = info.size
        let boxWidth = wide ? cell.x * 2 : cell.x
        // Fit every glyph's ink to its box, not just wide ones: a bold face a
        // shade wider, or a font monospaced for letters only, spills into the
        // next column and nothing clips it. One device pixel of tolerance keeps
        // ordinary text on the fast path.
        let pad = GlyphAtlas.bitmapPadding
        let ink = info.size.x - 2 * pad
        if info.isColor {
            let placed = Self.colorGlyphPlacement(
                info, cellOrigin: origin, boxWidth: boxWidth, cellHeight: cell.y)
            glyphOrigin = placed.origin
            glyphSize = placed.size
        } else if wide || ink > boxWidth + 1 {
            // Fit the ink, not the padded bitmap. The atlas adds a one-texel
            // transparent border against bleed; counting it in the ratio
            // shrank glyphs that were already a pixel over the cell.
            let inkWidth = max(1, ink)
            let inkHeight = max(1, info.size.y - 2 * pad)
            let fit = min(1, boxWidth / inkWidth, cell.y / inkHeight)
            let placed = Self.fittedGlyphPlacement(
                info, cellOrigin: origin, boxWidth: boxWidth, baseline: baseline, fit: fit)
            glyphOrigin = placed.origin
            glyphSize = placed.size
        } else {
            // Pixel-aligned: sampling at a fractional origin filters Core Text's
            // antialiasing twice and softens 12pt text.
            glyphOrigin.x = glyphOrigin.x.rounded()
            glyphOrigin.y = glyphOrigin.y.rounded()
        }
        return QuadInstance(origin: glyphOrigin, size: glyphSize, rgba: rgba, atlasIndex: info.atlasIndex)
    }

    /// Shrink an overwide glyph in place: keep the unscaled vertical centre
    /// so a Nerd Font icon that sat on the line does not drop toward the
    /// baseline when it is fitted to the cell.
    static func fittedGlyphPlacement(
        _ info: GlyphAtlas.GlyphInfo, cellOrigin: SIMD2<Float>, boxWidth: Float,
        baseline: Float, fit: Float
    ) -> (origin: SIMD2<Float>, size: SIMD2<Float>) {
        let size = info.size * fit
        let unscaledCenterY = baseline - info.bearing.y - info.size.y / 2
        return (
            SIMD2<Float>(
                cellOrigin.x + (boxWidth - size.x) / 2,
                cellOrigin.y + unscaledCenterY - size.y / 2),
            size
        )
    }

    /// Where a color glyph's quad goes in its box. The atlas drew it to fit
    /// two cells, so in a two-cell box it maps texel for texel; only a box
    /// the grid narrowed to one cell scales it down. Centred, on whole pixels:
    /// a bitmap sampled at a fractional origin blurs.
    static func colorGlyphPlacement(
        _ info: GlyphAtlas.GlyphInfo, cellOrigin: SIMD2<Float>, boxWidth: Float, cellHeight: Float
    ) -> (origin: SIMD2<Float>, size: SIMD2<Float>) {
        let scale = min(1, boxWidth / max(info.size.x, 1), cellHeight / max(info.size.y, 1))
        let size = info.size * scale
        return (
            SIMD2<Float>(
                (cellOrigin.x + (boxWidth - size.x) / 2).rounded(.down),
                (cellOrigin.y + (cellHeight - size.y) / 2).rounded(.down)),
            size
        )
    }

    /// Inset so a run of them reads as boxes, not a grid.
    private func appendMissingGlyphBox(
        at origin: SIMD2<Float>, cellWidth: Float, cellHeight: Float, color: SIMD4<Float>,
        into background: inout ContiguousArray<QuadInstance>
    ) {
        let thickness = max(1, Float(scaleValue).rounded(.down))
        let inset = max(thickness, (cellWidth * 0.12).rounded())
        let top = origin.y + max(thickness, (cellHeight * 0.15).rounded())
        let width = max(thickness * 2, cellWidth - inset * 2)
        let height = max(thickness * 2, cellHeight - (top - origin.y) * 2)
        let left = origin.x + inset
        background.append(
            QuadInstance(origin: .init(left, top), size: .init(width, thickness), color: color))
        background.append(
            QuadInstance(
                origin: .init(left, top + height - thickness), size: .init(width, thickness),
                color: color))
        background.append(
            QuadInstance(origin: .init(left, top), size: .init(thickness, height), color: color))
        background.append(
            QuadInstance(
                origin: .init(left + width - thickness, top), size: .init(thickness, height),
                color: color))
    }
}
