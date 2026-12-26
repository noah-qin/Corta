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

import CoreText
import CortaTerminal
import Foundation
import Metal
import Testing

@testable import Corta

/// Compare the actual bytes submitted for each pass using the same font,
/// palette and atlas. No drawable or window is needed.
@MainActor
@Suite(
    .serialized, .metalSerialized, .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct PlainASCIIRenderTests {
    private func makeRenderer(scale: CGFloat) throws -> TerminalRenderer {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let font = CTFontCreateWithName("Menlo" as CFString, 12, nil)
        let renderer = try TerminalRenderer(device: device, font: font, scale: scale)
        renderer.themeVariant = Theme.corta.dark
        return renderer
    }

    private func passes(_ renderer: TerminalRenderer, grid: Grid, row: Int, reference: Bool) -> [Data] {
        let line = grid.line(row)
        let selected = renderer.frameSelectedColumns
        defer { renderer.frameSelectedColumns = selected }
        // A nonempty selection disables the plain prefix. Put it beyond
        // the last stored cell so no character actually changes colour.
        if reference {
            renderer.frameSelectedColumns = Array(repeating: 0..<0, count: row + 1)
            renderer.frameSelectedColumns[row] = line.count..<(line.count + 1)
        }
        var background = ContiguousArray<QuadInstance>()
        var glyphs = ContiguousArray<QuadInstance>()
        var colorGlyphs = ContiguousArray<QuadInstance>()
        renderer.appendRowInstances(
            line: line, row: row, graphemes: grid.graphemes, background: &background,
            glyphs: &glyphs, colorGlyphs: &colorGlyphs)
        return [background, glyphs, colorGlyphs].map { $0.withUnsafeBytes { Data($0) } }
    }

    @Test func denseGateRowsMatchTheGeneralCellLoop() throws {
        let renderer = try makeRenderer(scale: 1)
        var terminal = Terminal(rows: 120, columns: 400, scrollbackLimit: 0)
        let run = String(repeating: "x", count: 399)
        for row in 0..<120 {
            terminal.feed(Array("\u{1B}[\(31 + row % 7)m\(run)\r\n".utf8))
        }
        terminal.feed(Array("\u{1B}[1;1Hy".utf8))
        let grid = terminal.grid
        renderer.updateInstances(grid: grid, scrollOffset: 0, cursorVisible: true, selection: nil)
        // As in the performance fixture, the final CRLF scrolls one row.
        #expect(renderer.cachedInstances[0].count == 1)
        #expect(renderer.cachedInstances[1].count == 119 * 399)
        for row in 0..<grid.rows {
            let actual = passes(renderer, grid: grid, row: row, reference: false)
            let expected = passes(renderer, grid: grid, row: row, reference: true)
            #expect(actual == expected, "D17 row \(row)")
        }
    }

    @Test func middleAtlasMissResumesAtTheFirstUncachedGlyph() throws {
        let renderer = try makeRenderer(scale: 2)
        var terminal = Terminal(rows: 1, columns: 32)
        terminal.feed(Array("xxx~ xxx".utf8))
        _ = try #require(renderer.glyphAtlas.glyph(forASCII: 0x78, style: .regular))
        try #require(renderer.glyphAtlas.asciiTable[0x7E] == nil)
        let cold = passes(renderer, grid: terminal.grid, row: 0, reference: false)
        #expect(cold[1].count == 7 * MemoryLayout<QuadInstance>.stride)
        #expect(renderer.glyphAtlas.asciiTable[0x7E] != nil)
        let warm = passes(renderer, grid: terminal.grid, row: 0, reference: false)
        let expected = passes(renderer, grid: terminal.grid, row: 0, reference: true)
        #expect(cold == expected)
        #expect(warm == expected)
    }

    @Test func mixedRowsKeepColorsRulesLinksAndShaping() throws {
        let renderer = try makeRenderer(scale: 2)
        let lines = [
            "Aa  \u{1B}[31mB\u{1B}[38;2;31;67;89mC\u{1B}[0mD",
            "xx\u{1B}[44m  yz\u{1B}[0m tails",
            "xx\u{1B}[4;58;5;2munderlined\u{1B}[0m tail",
            "xx\u{1B}]8;;https://example.org\u{1B}\\link\u{1B}]8;;\u{1B}\\ tail",
            "xx\u{1B}[1;3mBold\u{1B}[0;7mreverse\u{1B}[0m tail",
            "xx\u{1B}[2mdim\u{1B}[0;8minvisible\u{1B}[0m tail",
            "xxe\u{301} 界🙂 ─ tail",
        ]
        var terminal = Terminal(rows: lines.count, columns: 64)
        terminal.feed(Array(lines.joined(separator: "\r\n").utf8))
        let grid = terminal.grid
        renderer.updateInstances(
            grid: grid, scrollOffset: 0, cursorVisible: false, selection: nil,
            indexedOverrides: [1: RGB(red: 20, green: 150, blue: 80)])
        #expect(!grid.line(3)[2].hyperlink.isNone)
        #expect(!grid.line(6)[2].grapheme.isNone)
        for row in lines.indices {
            let expected = passes(renderer, grid: grid, row: row, reference: true)
            let actual = passes(renderer, grid: grid, row: row, reference: false)
            #expect(actual == expected, "Mixed row \(row)")
        }
    }
}
