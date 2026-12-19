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

import Testing
import simd

@testable import Corta

/// Powerline separators as cell geometry: they fill the snapped cell so a
/// Starship prompt's coloured blocks meet, including Maple Mono's 15×35 px
/// cell at 13 pt on a 2x display.
struct PowerlineGeometryTests {
    private static let cells: [SIMD3<Float>] = [
        [7, 18, 1], [15, 35, 2], [8, 20, 1], [16, 40, 2], [2, 4, 1],
    ]

    @Test func theSeparatorRangeAndOnlyThatRangeHasPieces() {
        for scalar in UInt32(0xE0B0)...0xE0BF {
            #expect(Powerline.pieces(for: scalar, width: 15, height: 35, scale: 2) != nil)
        }
        #expect(Powerline.pieces(for: 0xE0A0, width: 15, height: 35, scale: 2) == nil)
        #expect(Powerline.pieces(for: 0xE0C0, width: 15, height: 35, scale: 2) == nil)
        #expect(Powerline.pieces(for: 0x41, width: 15, height: 35, scale: 2) == nil)
    }

    @Test func piecesStayInsideTheCell() {
        for scalar in UInt32(0xE0B0)...0xE0BF {
            for size in Self.cells {
                let (width, height, scale) = (size.x, size.y, size.z)
                guard let pieces = Powerline.pieces(
                    for: scalar, width: width, height: height, scale: scale)
                else {
                    Issue.record("no pieces for U+\(String(scalar, radix: 16, uppercase: true))")
                    continue
                }
                #expect(pieces.count <= Powerline.capacity)
                #expect(!pieces.isEmpty)
                for rect in pieces {
                    #expect(rect.x >= 0 && rect.y >= 0 && rect.z > 0 && rect.w > 0)
                    #expect(
                        rect.x + rect.z <= width + 0.01 && rect.y + rect.w <= height + 0.01,
                        "U+\(String(scalar, radix: 16)) \(rect) outside \(width)x\(height)")
                }
            }
        }
    }

    @Test func filledCornersMatchPowerlineExtraSymbols() throws {
        for scalar: UInt32 in [0xE0B8, 0xE0BA, 0xE0BC, 0xE0BE] {
            let pieces = try #require(Powerline.pieces(for: scalar, width: 15, height: 35, scale: 2))
            func covers(_ x: Float, _ y: Float) -> Bool {
                pieces.contains { x >= $0.x && x < $0.x + $0.z && y >= $0.y && y < $0.y + $0.w }
            }
            let left = scalar == 0xE0B8 || scalar == 0xE0BC
            let bottom = scalar == 0xE0B8 || scalar == 0xE0BA
            #expect(covers(3, 17) == left)
            #expect(covers(12, 17) != left)
            #expect(covers(7, 8) != bottom)
            #expect(covers(7, 26) == bottom)
        }
    }

    @Test func thinSeparatorsHaveOnlyTheOpenStroke() throws {
        for scalar in stride(from: UInt32(0xE0B1), through: 0xE0BF, by: 2) {
            for height: Float in [35, 96, 259] {
                let pieces = try #require(Powerline.pieces(for: scalar, width: 15, height: height, scale: 2))
                #expect(pieces.first?.y == 0)
                let last = try #require(pieces.last)
                #expect(last.y + last.w == height)
                for (upper, lower) in zip(pieces, pieces.dropFirst()) {
                    #expect(upper.y + upper.w == lower.y)
                    #expect(upper.x <= lower.x + lower.z && lower.x <= upper.x + upper.z)
                }
                let middle = try #require(pieces.first { $0.y + $0.w > height / 2 })
                switch scalar {
                case 0xE0B1, 0xE0B5: #expect(middle.x > 10)
                case 0xE0B3, 0xE0B7: #expect(middle.x + middle.z < 5)
                default:
                    #expect(middle.x > 3 && middle.x + middle.z < 12)
                    let first = try #require(pieces.first)
                    #expect((first.x < last.x) == (scalar == 0xE0B9 || scalar == 0xE0BF))
                }
            }
        }
    }

    /// A filled right triangle has to reach the right edge at mid-cell, or
    /// the next segment's colour shows as a gap.
    @Test func filledSeparatorsReachTheJoiningEdge() throws {
        let width: Float = 15
        let height: Float = 35
        let mid = height / 2
        func covers(_ scalar: UInt32, x: Float, y: Float) throws -> Bool {
            let pieces = try #require(
                Powerline.pieces(for: scalar, width: width, height: height, scale: 2))
            return pieces.contains { rect in
                x >= rect.x && x < rect.x + rect.z && y >= rect.y && y < rect.y + rect.w
            }
        }
        #expect(try covers(0xE0B0, x: width - 0.5, y: mid))
        #expect(try covers(0xE0B2, x: 0.5, y: mid))
        #expect(try covers(0xE0B4, x: width - 0.5, y: mid))
        #expect(try covers(0xE0B6, x: 0.5, y: mid))
        #expect(try covers(0xE0B0, x: 0.5, y: 0.5), "right triangle keeps its left base")
        #expect(try covers(0xE0B0, x: 0.5, y: height - 0.5), "right triangle keeps its left base")
    }

    /// Maple Mono's folder and clock are wider than the cell, so they shrink.
    /// Scaling toward the baseline dropped them; the fitted quad keeps the
    /// unscaled centre.
    @Test func fittedIconsKeepTheirUnscaledVerticalCentre() {
        let info = GlyphAtlas.GlyphInfo(
            uvRect: .zero, atlasIndex: 0,
            size: SIMD2<Float>(26, 23),
            bearing: SIMD2<Float>(-1, -3))
        let baseline: Float = 27
        let fit: Float = 0.6
        let placed = TerminalRenderer.fittedGlyphPlacement(
            info, cellOrigin: .zero, boxWidth: 15, baseline: baseline, fit: fit)
        let unscaledCenter = baseline - info.bearing.y - info.size.y / 2
        let fittedCenter = placed.origin.y + placed.size.y / 2
        #expect(abs(fittedCenter - unscaledCenter) < 0.01)
        #expect(placed.size.x == info.size.x * fit)
        #expect(placed.origin.x == (15 - placed.size.x) / 2)
    }
}
