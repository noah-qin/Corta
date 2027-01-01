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
import CortaTerminal
import Metal
import Testing

@testable import Corta

/// Search matches paint as overlay quads, the current
/// match reads differently from the rest, and the overlay moves with the
/// scroll offset exactly like a selection does.
/// `.serialized`: these build a `GlyphAtlas`, which is single-threaded
/// by design — see the type's comment.
@MainActor
@Suite(
    .serialized, .metalSerialized, .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct SearchHighlightRenderTests {
    @discardableResult
    private static func draw(
        _ fixture: RenderFixture, grid: Grid, scrollOffset: Int,
        searchMatches: [TerminalSelection], currentSearchMatchIndex: Int?
    ) -> MTLTexture {
        let texture = MetalRenderTarget.make(
            device: fixture.renderer.backend.device, width: fixture.width, height: fixture.height)
        fixture.renderer.renderAndWait(
            grid: grid, scrollOffset: scrollOffset, cursorVisible: false, selection: nil,
            searchMatches: searchMatches, currentSearchMatchIndex: currentSearchMatchIndex,
            into: FrameTarget(
                texture: texture, rect: CGRect(x: 0, y: 0, width: fixture.width, height: fixture.height),
                drawableSize: CGSize(width: fixture.width, height: fixture.height)))
        return texture
    }

    /// Two matches on otherwise blank columns: row 1 and row 2 of a 10x4
    /// grid, both over columns 4...8 so glyph ink never confuses the tint.
    @Test func matchesHighlightAndTheCurrentOneReadsDifferently() throws {
        guard let fixture = try RenderFixture() else {
            Issue.record("No Metal device available in this environment")
            return
        }
        let grid = Grid(rows: 4, columns: 10)
        let matches = [1, 2].map { row in
            TerminalSelection(
                start: GridPosition(row: row, column: 4),
                end: GridPosition(row: row, column: 8))
        }

        let plain = Self.draw(
            fixture, grid: grid, scrollOffset: 0, searchMatches: matches,
            currentSearchMatchIndex: nil)
        let row1 = fixture.cellCenter(column: 6, row: 1)
        let row2 = fixture.cellCenter(column: 6, row: 2)
        let outside = fixture.cellCenter(column: 2, row: 1)
        // The pass clears to opaque black, so tint shows in the colour
        // channels: the match colour, the theme's yellow, carries red.
        #expect(MetalRenderTarget.pixel(of: plain, x: row1.x, y: row1.y).r > 0, "a match paints its cells")
        #expect(
            MetalRenderTarget.pixel(of: plain, x: outside.x, y: outside.y).r == 0,
            "cells outside every match stay clear")

        let withCurrent = Self.draw(
            fixture, grid: grid, scrollOffset: 0, searchMatches: matches,
            currentSearchMatchIndex: 1)
        // The same yellow at 0.7 alpha paints more red than at 0.35.
        #expect(
            MetalRenderTarget.pixel(of: withCurrent, x: row2.x, y: row2.y).r
                > MetalRenderTarget.pixel(of: withCurrent, x: row1.x, y: row1.y).r,
            "the current match paints more strongly than the others")
    }

    @Test func searchHighlightsIncludeTheTrailingHalfOfWideEndGlyphs() throws {
        let fixture = try #require(try RenderFixture())
        var terminal = Terminal(rows: 4, columns: 10)
        terminal.feed(Array("QA中\r\nQAa\r\n      QA中\r\n".utf8))
        // Search returns the position of the final glyph, not its spacer.
        let matches = [0, 0, 6].enumerated().map { row, column in
            TerminalSelection(
                start: GridPosition(row: row, column: column),
                end: GridPosition(row: row, column: column + 2))
        }
        for offset in [0, 1] {
            if offset == 1 { terminal.feed(Array("\r\n".utf8)) }
            let plain = Self.draw(
                fixture, grid: terminal.grid, scrollOffset: offset,
                searchMatches: [], currentSearchMatchIndex: nil)
            let marked = Self.draw(
                fixture, grid: terminal.grid, scrollOffset: offset,
                searchMatches: matches, currentSearchMatchIndex: 0)
            // Compare with the same unmarked text, including glyph ink.
            func tinted(_ column: Int, row: Int) -> Bool {
                let x = fixture.cellCenter(column: column, row: row).x
                let height = Int(fixture.renderer.metrics.cellHeight)
                return (row * height..<(row + 1) * height).contains { y in
                    MetalRenderTarget.pixel(of: marked, x: x, y: y).r
                        > MetalRenderTarget.pixel(of: plain, x: x, y: y).r
                }
            }
            #expect(tinted(2, row: 0))
            #expect(tinted(3, row: 0))
            #expect(!tinted(4, row: 0))
            #expect(tinted(2, row: 1))
            #expect(!tinted(3, row: 1))
            #expect(tinted(9, row: 2))
            #expect(!tinted(0, row: 3))
        }
    }
}
