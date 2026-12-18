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

/// Offer the form the height below the toolbar, then give AppKit the
/// actual height it needs. Short lists leave no empty space. If the list
/// reaches its minimum height, the sheet grows to keep the buttons reachable.
struct RemoteConnectLayout: Layout {
    let availableHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: availableHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: availableHeight))
    }
}

/// Animate the height reported to the hosting panel on every frame.
/// Inserting the entire grid at once resizes the sheet immediately and
/// leaves SwiftUI animating the form from the centre of the new bounds.
struct RemoteConnectDisclosure<Content: View>: View, Animatable {
    var progress: CGFloat
    @ViewBuilder var content: () -> Content

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        if progress > 0 {
            Reveal(fraction: progress) { content() }
                .clipped()
                .opacity(progress)
                .allowsHitTesting(progress >= 1)
                .accessibilityHidden(progress < 1)
                .transition(.identity)
                .transaction { $0.animation = nil }
        }
    }

    // Lay out the single grid at its natural height, including validation
    // messages. Only the visible portion changes as it opens from the top.
    private struct Reveal: Layout {
        let fraction: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let full = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: full.width, height: full.height * fraction)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
