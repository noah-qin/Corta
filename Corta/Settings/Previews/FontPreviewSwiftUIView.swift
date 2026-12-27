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
import CoreText
import CortaTerminal
import SwiftUI

/// Owned by SettingsModel for the lifetime of one resolved font and its text options.
/// Theme edits only recolor these runs. Moving between displays can change the pixel grid.
final class FontPreview {
    let font: CTFont
    let options: TextOptions
    private var cached: Layout?

    init(font: CTFont, options: TextOptions) {
        self.font = font
        self.options = options
    }

    func layout(scale: CGFloat) -> Layout {
        if let cached, cached.scale == scale { return cached }
        let layout = Layout(font: font, options: options, scale: scale)
        cached = layout
        return layout
    }

    // Terminal output, not translatable UI copy. Let the parser assign columns,
    // including the variation selector, wide spacers and ANSI colors.
    static let prompt = "~/corta $ echo hello"
    static let sample: CortaTerminal.Grid = {
        var terminal = Terminal(rows: 3, columns: 32)
        let status = "\u{1b}[32mok  \u{1b}[31mfailed\u{1b}[0m"
        terminal.feed(Array("\(prompt)\r\n\(status)\r\nA中B │ 日本語 한국어 │ ✅ ❤️".utf8))
        return terminal.grid
    }()

    final class Layout {
        let scale: CGFloat
        let metrics: CellMetrics
        let cells: [SampleCell]

        init(font: CTFont, options: TextOptions, scale: CGFloat) {
            self.scale = scale
            metrics = CellMetrics(font: font, scale: scale, lineSpacing: options.lineSpacing)
            let size = CTFontGetSize(font) * scale
            let base = TerminalFont.pinningCascadeList(font, size: size, cjk: options.cjkFamily)
            let japanese = TerminalFont.pinningCascadeList(base, size: size, lead: .japanese, cjk: options.cjkFamily)
            let korean = TerminalFont.pinningCascadeList(base, size: size, lead: .korean, cjk: options.cjkFamily)
            let grid = FontPreview.sample
            let pixels = metrics.scaled(by: scale)
            var cells: [SampleCell] = []
            var hits = 0
            for row in 0..<grid.rows {
                let line = grid.rowTextWithColumns(row)
                for (character, column) in zip(line.text, line.columns) where character != " " {
                    let cell = grid[row, column]
                    let face = GlyphAtlas.requestedFont(
                        for: cell.scalar, base: base, kana: japanese, hangul: korean)
                    let runs = GlyphAtlas.shape(
                        String(character), requested: face, options: options, fallbackHits: &hits
                    ).runs
                    let wide = cell.attributes.contains(.wide)
                    cells.append(SampleCell(
                        row: row, column: column, wide: wide,
                        ansi: cell.foreground.index, separator: character == "│", runs: runs,
                        placements: runs.map { Self.placement(for: $0, wide: wide, in: pixels) }))
                }
            }
            self.cells = cells
        }

        /// Fit ink in device pixels, preserving the primary baseline for outlines.
        private static func placement(
            for run: GlyphAtlas.ShapedRun, wide: Bool, in metrics: CellMetrics
        ) -> CGAffineTransform {
            let width = metrics.cellWidth * (wide ? 2 : 1)
            let height = metrics.cellHeight
            let pad = CGFloat(GlyphAtlas.bitmapPadding) * 2
            if let bitmap = run.ctRun {
                let bounds = CTRunGetImageBounds(bitmap, nil, CFRange())
                guard !bounds.isEmpty else { return .identity }
                let fit = min((width - pad) / bounds.width, (height - pad) / bounds.height)
                return CGAffineTransform(translationX: width / 2, y: height / 2)
                    .scaledBy(x: fit, y: -fit).translatedBy(x: -bounds.midX, y: -bounds.midY)
            }
            let ink = GlyphAtlas.outlineBounds(of: run)
            let fitted = wide || ink.width > width + 1
            let fit = fitted ? min(1, width / ceil(ink.width + pad), height / ceil(ink.height + pad)) : 1
            let offset = fitted ? width / 2 - ink.midX * fit : 0
            return CGAffineTransform(translationX: offset, y: metrics.baselineOffset).scaledBy(x: fit, y: -fit)
        }
    }

    struct SampleCell {
        let row: Int
        let column: Int
        let wide: Bool
        let ansi: UInt8?
        let separator: Bool
        let runs: [GlyphAtlas.ShapedRun]
        let placements: [CGAffineTransform]

        func draw(in context: CGContext, metrics: CellMetrics, scale: CGFloat) {
            let width = metrics.cellWidth * (wide ? 2 : 1)
            let height = metrics.cellHeight
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: CGFloat(column) * metrics.cellWidth, y: CGFloat(row) * height)
            if separator {
                context.fill(CGRect(x: (width / 2).rounded(.down), y: 0, width: scale, height: height))
                return
            }
            if runs.isEmpty {
                context.setLineWidth(scale)
                context.stroke(CGRect(x: 0, y: 0, width: width, height: height)
                    .insetBy(dx: max(scale, width * 0.12), dy: height * 0.15))
                return
            }
            for (run, placement) in zip(runs, placements) {
                context.saveGState()
                context.concatenate(placement)
                context.textMatrix = .identity
                context.textPosition = .zero
                if let bitmap = run.ctRun {
                    CTRunDraw(bitmap, context, CFRange())
                } else {
                    CTFontDrawGlyphs(run.font, run.glyphs, run.positions, run.glyphs.count, context)
                }
                context.restoreGState()
            }
        }
    }
}

struct FontPreviewSwiftUIView: View {
    let theme: Theme
    let preview: FontPreview
    let isDark: Bool
    var cursorStyle: CursorStyle?
    @Environment(\.displayScale) private var scale

    private var variant: Theme.Variant { theme.variant(dark: isDark) }

    var body: some View {
        let layout = preview.layout(scale: scale)
        let metrics = layout.metrics
        let palette = variant
        Canvas { context, _ in
            context.withCGContext { graphics in
                graphics.scaleBy(x: 1 / layout.scale, y: 1 / layout.scale)
                let pixels = layout.metrics.scaled(by: layout.scale)
                for cell in layout.cells {
                    let tint = cell.ansi.map { palette.ansi[Int($0)] } ?? palette.foreground
                    graphics.setFillColor(Self.color(tint).cgColor)
                    graphics.setStrokeColor(Self.color(tint).cgColor)
                    cell.draw(in: graphics, metrics: pixels, scale: layout.scale)
                }
            }
        }
        .frame(height: metrics.cellHeight * CGFloat(FontPreview.sample.rows))
        .overlay(alignment: .topLeading) {
            if let cursorStyle {
                Group {
                    if [.blinkingBlock, .blinkingBar, .blinkingUnderline].contains(cursorStyle) {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            previewCursor(cursorStyle, metrics)
                                .opacity(Int(context.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 ? 1 : 0)
                        }
                    } else { previewCursor(cursorStyle, metrics) }
                }
                .offset(x: CGFloat(FontPreview.prompt.count) * metrics.cellWidth)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .background(SwiftUI.Color(nsColor: Self.color(palette.background)),
            in: RoundedRectangle(cornerRadius: CortaDesign.Radius.control))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
    }

    private func previewCursor(_ style: CursorStyle, _ metrics: CellMetrics) -> some View {
        let bar = style == .bar || style == .blinkingBar
        let underline = style == .underline || style == .blinkingUnderline
        let stroke = max(2, (metrics.cellHeight * scale / 8).rounded(.down)) / scale
        return Rectangle().fill(SwiftUI.Color(nsColor: Self.color(variant.cursor)))
            .frame(width: bar ? stroke : metrics.cellWidth, height: underline ? stroke : metrics.cellHeight)
            .frame(width: metrics.cellWidth, height: metrics.cellHeight,
                   alignment: underline ? .bottomLeading : .leading)
    }

    private static func color(_ value: SIMD4<Float>) -> NSColor {
        NSColor(srgbRed: CGFloat(value.x), green: CGFloat(value.y), blue: CGFloat(value.z), alpha: CGFloat(value.w))
    }
}
