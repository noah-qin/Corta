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
import SwiftUI

/// Use one bounded snapshot while the inner display pivots around its
/// midpoint. The live Metal view stays attached, with no per-frame copies.
struct SimulatorHingeEffect: ViewModifier {
    let model: SimulatorSidebarModel
    let controller: SimulatorLiveDisplayController
    let layout: SimulatorDeviceStageLayout

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var snapshot: NSImage?
    @State private var angle = 0.0

    func body(content: Content) -> some View {
        content
            .opacity(snapshot == nil ? 1 : 0)
            .overlay {
                if let snapshot {
                    VStack(spacing: 0) {
                        half(snapshot, top: true)
                        half(snapshot, top: false)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .allowsHitTesting(snapshot == nil)
            .onChange(of: model.isChangingHinge) { _, pending in
                if pending && model.hingeAction == .fold {
                    animate(opening: false)
                } else if !pending && angle != 0 {
                    snapshot = nil
                }
            }
            .onChange(of: model.hingeAction) { old, new in
                if old == .unfold && new == .fold {
                    animate(opening: true)
                } else {
                    snapshot = nil
                }
            }
    }

    private func animate(opening: Bool) {
        guard !reduceMotion, model.hasLiveStream, model.zoom == 1,
            let image = controller.captureCurrentSnapshotImage() else { return }
        snapshot = image
        angle = opening ? 65 : 0
        // Start after the two halves have entered the view hierarchy.
        Task { @MainActor in
            await Task.yield()
            guard snapshot === image else { return }
            withAnimation(.easeInOut(duration: 0.38)) {
                angle = opening ? 0 : 65
            } completion: {
                if opening && snapshot === image { snapshot = nil }
            }
        }
    }

    private func half(_ image: NSImage, top: Bool) -> some View {
        let radius = layout.screenCornerRadii.topLeading
        let edge: UnitPoint = top ? .bottom : .top
        return Image(nsImage: image)
            .resizable()
            .frame(width: layout.screenSize.width, height: layout.screenSize.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .padding(layout.bezel)
            .background(.black, in: .rect(cornerRadius: radius + layout.bezel))
            .frame(height: layout.outerSize.height / 2, alignment: top ? .top : .bottom)
            .clipped()
            .overlay {
                LinearGradient(colors: [.black.opacity(0.44), .clear],
                               startPoint: edge, endPoint: .center)
                    .opacity(angle / 65)
            }
            .rotation3DEffect(.degrees(top ? angle : -angle), axis: (1, 0, 0), anchor: edge, perspective: 0.42)
    }
}
