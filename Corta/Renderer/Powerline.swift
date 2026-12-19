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

import simd

/// Powerline separators (U+E0B0–U+E0BF) drawn as geometry, not glyphs.
/// Fonts draw these to the advance, often spilling a fraction of a cell so
/// neighbouring segments join. The grid snaps that advance down to a whole
/// device pixel (`CellMetrics`), and the renderer then shrinks any ink wider
/// than the cell — including the atlas padding — so a Starship prompt opens
/// gaps between its coloured blocks. Filling the snapped cell joins them.
nonisolated enum Powerline {
    /// One span per pixel row of a tall cell, plus a little headroom.
    static let capacity = 128

    struct Pieces: RandomAccessCollection {
        private var storage = InlineArray<128, SIMD4<Float>>(repeating: .zero)
        private(set) var endIndex = 0
        var startIndex: Int { 0 }
        subscript(position: Int) -> SIMD4<Float> { storage[position] }
        mutating func append(_ rect: SIMD4<Float>) {
            storage[endIndex] = rect
            endIndex += 1
        }
    }

    private struct SpanRequest {
        var width: Float
        var height: Float
        var scale: Float
        /// The flat side is on the left and the shape points right.
        var tipRight: Bool
        var filled: Bool
        var kind: Kind

        enum Kind {
            case triangle
            case halfCircle
            /// A right triangle filling one corner; `fullAtBottom` puts its
            /// long edge on the cell's bottom (y grows downward).
            case corner(fullAtBottom: Bool)
        }
    }

    /// Nil for a scalar that isn't a Powerline separator.
    ///
    /// Even scalars are filled shapes; the odd one after each is the thin
    /// outline of its slanted or curved edge only — `>` for U+E0B1, `)` for
    /// U+E0B5, `\` for U+E0B9 — without a stroke on the flat side.
    static func pieces(for scalar: UInt32, width: Float, height: Float, scale: Float) -> Pieces? {
        guard scalar >= 0xE0B0, scalar <= 0xE0BF, width > 0, height > 0 else { return nil }
        let filled = scalar & 1 == 0
        let tipRight: Bool
        let kind: SpanRequest.Kind
        switch scalar {
        case 0xE0B0, 0xE0B1: (tipRight, kind) = (true, .triangle)  // ▶ >
        case 0xE0B2, 0xE0B3: (tipRight, kind) = (false, .triangle)  // ◀ <
        case 0xE0B4, 0xE0B5: (tipRight, kind) = (true, .halfCircle)  // ◗ )
        case 0xE0B6, 0xE0B7: (tipRight, kind) = (false, .halfCircle)  // ◖ (
        case 0xE0B8, 0xE0B9: (tipRight, kind) = (true, .corner(fullAtBottom: true))  // ◣ \
        case 0xE0BA, 0xE0BB: (tipRight, kind) = (false, .corner(fullAtBottom: true))  // ◢ /
        case 0xE0BC, 0xE0BD: (tipRight, kind) = (true, .corner(fullAtBottom: false))  // ◤ /
        default: (tipRight, kind) = (false, .corner(fullAtBottom: false))  // ◥ \
        }
        return spans(
            SpanRequest(
                width: width, height: height, scale: scale, tipRight: tipRight, filled: filled,
                kind: kind))
    }

    private static func spans(_ request: SpanRequest) -> Pieces {
        var pieces = Pieces()
        let width = request.width
        let height = request.height
        let rows = max(1, Int(height.rounded(.up)))
        let step = Float((rows + capacity - 1) / capacity)
        let thickness = min(max(1, request.scale.rounded(.down)), width)
        var top = request.filled ? 0 : filledLength(request, y: 0)
        var rowY: Float = 0
        while rowY < height, pieces.endIndex < capacity {
            let band = min(step, height - rowY)
            if request.filled {
                let length = filledLength(request, y: rowY + band / 2)
                pieces.append(.init(request.tipRight ? 0 : width - length, rowY, length, band))
            } else {
                // The edge where it crosses the band's top and bottom, so a
                // shallow stretch of the curve stays one connected stroke.
                let bottom = filledLength(request, y: rowY + band)
                let near = min(top, bottom)
                let far = max(top, bottom)
                top = bottom
                let start = max(0, near - thickness)
                let length = max(thickness, far - start)
                let left = request.tipRight ? start : width - start - length
                pieces.append(.init(max(0, left), rowY, length, band))
            }
            rowY += band
        }
        return pieces
    }

    /// How far the filled shape reaches from its flat side at height `y`.
    private static func filledLength(_ request: SpanRequest, y: Float) -> Float {
        let width = request.width
        let height = request.height
        let mid = height / 2
        let fraction: Float
        switch request.kind {
        case .triangle:
            fraction = 1 - min(1, abs(y - mid) / max(mid, 0.5))
        case .halfCircle:
            let delta = (y - mid) / max(mid, 0.5)
            fraction = max(0, 1 - delta * delta).squareRoot()
        case .corner(let fullAtBottom):
            let down = min(1, max(0, y / height))
            fraction = fullAtBottom ? down : 1 - down
        }
        // Keep a one-pixel base on the flat side so the separator still
        // meets the cell above and below at the tapered tips.
        return min(width, max(width * fraction, 1))
    }
}
