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
import Testing

@testable import Corta

@MainActor
@Suite(
    .serialized, .metalSerialized,
    .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct GlyphUploadTests {
    /// Plain ASCII with the cursor hidden leaves the glyph pass as the only
    /// source of instance bytes. One free column lets a row grow in place.
    @MainActor
    private struct Screen {
        let renderer: TerminalRenderer
        let frame: FrameTarget
        var terminal: Terminal
        let fullBytes: Int

        init(columns: Int = 192, rows: Int = 64) throws {
            let fixture = try #require(try RenderFixture(columns: columns, rows: rows))
            renderer = fixture.renderer
            renderer.themeVariant = Theme.corta.dark
            let size = CGSize(width: fixture.width, height: fixture.height)
            let texture = MetalRenderTarget.make(
                device: renderer.backend.device, width: fixture.width, height: fixture.height)
            frame = FrameTarget(texture: texture, rect: CGRect(origin: .zero, size: size), drawableSize: size)
            terminal = Terminal(rows: rows, columns: columns, scrollbackLimit: 0)
            let line = String(repeating: "x", count: columns - 1)
            // Scrolling a blank first row off the top preserves the glyph count.
            terminal.feed(Array(String(repeating: "\r\n" + line, count: rows - 1).utf8))
            fullBytes = (rows - 1) * (columns - 1) * renderer.instanceStride
        }

        func draw(sourceLocation: SourceLocation = #_sourceLocation) {
            renderer.renderAndWait(
                grid: terminal.grid, cursorVisible: false, selection: nil, into: frame,
                sourceLocation: sourceLocation)
            #if DEBUG
            #expect(renderer.backend.glyphBufferMatches(renderer.cachedGlyphs), sourceLocation: sourceLocation)
            #endif
        }

        /// Cold slots and every invalidated slot need a complete first copy.
        func expectFullRingUpload(sourceLocation: SourceLocation = #_sourceLocation) {
            for _ in 0..<Metal4Backend.frameSlotCount {
                draw(sourceLocation: sourceLocation)
                #expect(renderer.uploadedInstanceBytes == fullBytes, sourceLocation: sourceLocation)
            }
        }
    }

    @Test func oneChangedRowOnlyUploadsThatRowInALargePane() throws {
        var screen = try Screen()
        try #require(screen.fullBytes >= 256 * 1024)
        screen.expectFullRingUpload()
        screen.terminal.feed(Array("\u{1B}[27;12Hy".utf8))
        screen.draw()
        let renderer = screen.renderer
        #expect(renderer.lastRebuiltRowCount == 1)
        #expect(renderer.uploadedInstanceBytes == renderer.glyphCounts[26] * renderer.instanceStride)
    }

    @Test func eachSlotCatchesUpWithChangesPreparedWithoutADrawable() throws {
        var screen = try Screen()
        screen.expectFullRingUpload()
        let renderer = screen.renderer
        for row in [7, 13, 17, 11] {
            screen.terminal.feed(Array("\u{1B}[\(row);4Hy".utf8))
            screen.draw()
            #expect(renderer.uploadedInstanceBytes < screen.fullBytes / 2)
        }

        // The scheduler may prepare a frame and then fail to get a drawable.
        screen.terminal.feed(Array("\u{1B}[21;3Hz".utf8))
        #expect(
            renderer.updateInstances(
                grid: screen.terminal.grid, scrollOffset: 0, cursorVisible: false, selection: nil))
        screen.terminal.feed(Array("\u{1B}[5;8Hw".utf8))
        for _ in 0..<Metal4Backend.frameSlotCount {
            screen.draw()
            #expect(renderer.uploadedInstanceBytes > 0)
            #expect(renderer.uploadedInstanceBytes < screen.fullBytes / 2)
        }
        screen.draw()
        #expect(renderer.uploadedInstanceBytes == 0)
    }

    @Test func queuedEditsAndSelectionMatchAFullFramePixelForPixel() throws {
        var screen = try Screen()
        screen.expectFullRingUpload()
        let renderer = screen.renderer
        // Submit the first two frames without waiting for their completions.
        for row in [4, 8] {
            screen.terminal.feed(Array("\u{1B}[\(row);13Hq".utf8))
            renderer.render(grid: screen.terminal.grid, cursorVisible: false, selection: nil, into: screen.frame)
        }
        let selection = TerminalSelection(
            SelectionRange(anchor: SelectionPoint(row: 9, column: 2), head: SelectionPoint(row: 9, column: 12)),
            grid: screen.terminal.grid)
        renderer.renderAndWait(
            grid: screen.terminal.grid, cursorVisible: false, selection: selection, into: screen.frame)
        #expect(renderer.uploadedInstanceBytes < screen.fullBytes / 2)
        let partial = RenderReferenceTests.bytes(of: screen.frame.texture)
        renderer.invalidate()
        renderer.renderAndWait(
            grid: screen.terminal.grid, cursorVisible: false, selection: selection, into: screen.frame)
        let full = RenderReferenceTests.bytes(of: screen.frame.texture)
        #expect(partial.elementsEqual(full))
    }

    @Test func layoutChangesInvalidateEverySlotEvenWhenTheTotalCountIsUnchanged() throws {
        var screen = try Screen()
        screen.expectFullRingUpload()
        screen.terminal.feed(Array("\u{1B}[2;3H \u{1B}[8;192Hy".utf8))
        screen.expectFullRingUpload()
        #expect(screen.renderer.glyphCounts[1] == 190)
        #expect(screen.renderer.glyphCounts[7] == 192)

        let scrolls = screen.terminal.grid.scrollEventsTotal
        // The exposed row is blank too. Only the retained glyphs' Y positions change.
        screen.terminal.feed(Array("\u{1B}[1S".utf8))
        #expect(screen.terminal.grid.scrollEventsTotal > scrolls)
        screen.expectFullRingUpload()

        screen.renderer.invalidate()
        screen.expectFullRingUpload()
    }

    @Test func smallPanesStillUploadAllGlyphsOnEachDraw() throws {
        var screen = try Screen(columns: 80, rows: 24)
        try #require(screen.fullBytes < 256 * 1024)
        screen.expectFullRingUpload()
        screen.terminal.feed(Array("\u{1B}[2;3Hy".utf8))
        screen.draw()
        #expect(screen.renderer.uploadedInstanceBytes == screen.fullBytes)
    }
}
