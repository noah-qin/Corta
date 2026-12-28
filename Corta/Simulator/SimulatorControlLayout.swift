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

import SwiftUI

/// Keep the native Duo controls mounted once while the sidebar changes width.
/// Measure the translated orientation group at its ideal size before wrapping.
struct SimulatorControlLayout: Layout {
    static let buttonSpacing: CGFloat = 1
    static let inset: CGFloat = 4

    static func frames(for sizes: [CGSize], width: CGFloat?) -> [CGRect] {
        let gap: CGFloat = 8
        let total = sizes.reduce(CGFloat.zero) { $0 + $1.width } + gap * CGFloat(sizes.count - 1)
        let stacked = total > (width ?? .infinity)
        let widest = sizes.map(\.width).max() ?? 0
        let tallest = sizes.map(\.height).max() ?? 0
        var offset: CGFloat = 0
        return sizes.map { size in
            let origin = stacked
                ? CGPoint(x: (widest - size.width) / 2, y: offset)
                : CGPoint(x: offset, y: (tallest - size.height) / 2)
            offset += (stacked ? size.height : size.width) + gap
            return CGRect(origin: origin, size: size)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return Self.frames(for: sizes, width: proposal.width).reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        for (view, frame) in zip(subviews, Self.frames(for: sizes, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: .unspecified)
        }
    }
}
