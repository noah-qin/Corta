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
        var tipRight: Bool
        var filled: Bool
        var kind: Kind

        enum Kind {
            case triangle
            case halfCircle
            case corner(upper: Bool)
        }
    }

    /// Nil for a scalar that isn't a Powerline separator.
    static func pieces(for scalar: UInt32, width: Float, height: Float, scale: Float) -> Pieces? {
        guard scalar >= 0xE0B0, scalar <= 0xE0BF, width > 0, height > 0 else { return nil }
        let filled = scalar & 1 == 0
        let request: SpanRequest
        switch scalar {
        case 0xE0B0, 0xE0B1:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: true, filled: filled,
                kind: .triangle)
        case 0xE0B2, 0xE0B3:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: false, filled: filled,
                kind: .triangle)
        case 0xE0B4, 0xE0B5:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: true, filled: filled,
                kind: .halfCircle)
        case 0xE0B6, 0xE0B7:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: false, filled: filled,
                kind: .halfCircle)
        case 0xE0B8, 0xE0B9:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: true, filled: filled,
                kind: .corner(upper: false))
        case 0xE0BA, 0xE0BB:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: false, filled: filled,
                kind: .corner(upper: false))
        case 0xE0BC, 0xE0BD:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: false, filled: filled,
                kind: .corner(upper: true))
        default:
            request = SpanRequest(
                width: width, height: height, scale: scale, tipRight: true, filled: filled,
                kind: .corner(upper: true))
        }
        return spans(request)
    }

    private static func spans(_ request: SpanRequest) -> Pieces {
        var pieces = Pieces()
        let height = request.height
        let rows = max(1, Int(height.rounded(.up)))
        let step = Float((rows + capacity - 1) / capacity)
        var rowY: Float = 0
        while rowY < height, pieces.endIndex < capacity {
            let band = min(step, height - rowY)
            let (start, length) = span(request, rowY: rowY, band: band)
            if request.filled {
                if length > 0 { pieces.append(.init(start, rowY, length, band)) }
            } else if length > 0, pieces.endIndex + 2 <= capacity {
                let thickness = min(max(1, request.scale.rounded(.down)), max(length, 1))
                if request.tipRight {
                    pieces.append(.init(0, rowY, thickness, band))
                    let edge = max(0, start + length - thickness)
                    pieces.append(.init(edge, rowY, min(thickness, request.width - edge), band))
                } else {
                    pieces.append(.init(request.width - thickness, rowY, thickness, band))
                    pieces.append(.init(start, rowY, min(thickness, length), band))
                }
            }
            rowY += band
        }
        return pieces
    }

    private static func span(_ request: SpanRequest, rowY: Float, band: Float) -> (Float, Float) {
        let width = request.width
        let height = request.height
        let midY = rowY + band / 2
        let fraction: Float
        switch request.kind {
        case .triangle:
            let mid = height / 2
            let edge = min(1, abs(midY - mid) / max(mid, 0.5))
            fraction = 1 - edge
        case .halfCircle:
            let mid = height / 2
            let delta = (midY - mid) / max(mid, 0.5)
            fraction = max(0, 1 - delta * delta).squareRoot()
        case .corner(let upper):
            fraction = min(1, max(0, upper ? midY / height : 1 - midY / height))
        }
        // Keep a one-pixel base on the flat side so the separator still
        // meets the cell above and below at the tapered tips.
        let length = max(width * fraction, 1)
        return request.tipRight ? (0, length) : (width - length, length)
    }
}
