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
import Metal
import Testing

@testable import Corta

/// Starship-style Powerline separators have to meet the cell edge. A font
/// glyph scaled into a snapped-down cell left a gap; geometry fills it.
@MainActor
@Suite(
    "Powerline rendering", .serialized, .metalSerialized,
    .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct PowerlineRenderTests {
    @Test func filledSeparatorsInkTheJoiningEdge() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)
        for scale: CGFloat in [1, 2] {
            let renderer = try TerminalRenderer(device: device, font: font, scale: scale)
            var terminal = Terminal(rows: 1, columns: 7)
            let prompt = "\u{1B}[38;2;232;145;160m\u{E0B6}\u{E0B0}\u{E0B4}\u{E0B1}\u{E0B5}\u{E0B8}"
            terminal.feed(Array(prompt.utf8))
            let cellWidth = Int(renderer.metrics.cellWidth)
            let cellHeight = Int(renderer.metrics.cellHeight)
            let width = 7 * cellWidth
            let height = cellHeight
            let texture = MetalRenderTarget.make(device: device, width: width, height: height)
            renderer.renderAndWait(
                grid: terminal.grid, cursorVisible: false, selection: nil,
                into: FrameTarget(
                    texture: texture, rect: CGRect(x: 0, y: 0, width: width, height: height),
                    drawableSize: CGSize(width: width, height: height)))
            let midY = cellHeight / 2
            let background = MetalRenderTarget.pixel(of: texture, x: 6 * cellWidth, y: midY)
            for column in [3, 4] {
                let flat = MetalRenderTarget.pixel(of: texture, x: column * cellWidth, y: midY)
                let tip = MetalRenderTarget.pixel(of: texture, x: (column + 1) * cellWidth - 1, y: midY)
                #expect(flat == background)
                #expect(tip != background)
            }
            let center = 5 * cellWidth + cellWidth / 2
            #expect(MetalRenderTarget.pixel(of: texture, x: center, y: cellHeight / 4) == background)
            #expect(MetalRenderTarget.pixel(of: texture, x: center, y: 3 * cellHeight / 4) != background)
            // Left cap fills the right edge of its cell; the triangle does too.
            let leftCap = MetalRenderTarget.pixel(of: texture, x: cellWidth - 1, y: midY)
            let triangle = MetalRenderTarget.pixel(of: texture, x: 2 * cellWidth - 1, y: midY)
            #expect(Int(leftCap.r) + Int(leftCap.g) + Int(leftCap.b) > 80, "scale \(scale) left cap")
            #expect(Int(triangle.r) + Int(triangle.g) + Int(triangle.b) > 80, "scale \(scale) triangle")
        }
    }
}
