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

/// Android delivers already-turned pixels. A live iOS surface stays in
/// device axes. Fit the entire assembly at every intermediate angle.
struct SimulatorPreviewTurn: ViewModifier, Animatable {
    var angle: Double
    let destination: Double
    let device: CGSize
    let viewport: CGSize
    var rotatesSurface = false

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    static func delta(
        from start: SimctlManager.PhysicalOrientation, to end: SimctlManager.PhysicalOrientation
    ) -> Double {
        if start == end { return 0 }
        if start.rotated(.right) == end { return 90 }
        return start.rotated(.left) == end ? -90 : 180
    }

    var residual: Double { angle - destination }

    var rotation: Double { rotatesSurface ? angle : residual }

    var scale: CGFloat {
        guard device.width > 0, device.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
        guard residual != 0 else { return 1 }
        // The layout already fits the destination. Normalize against it
        // so the first frame matches the previous fitted size too.
        return fit(at: rotation) / fit(at: rotatesSurface ? destination : 0)
    }

    private func fit(at degrees: Double) -> CGFloat {
        let radians = degrees * .pi / 180
        let horizontal = abs(cos(radians)), vertical = abs(sin(radians))
        let width = device.width * horizontal + device.height * vertical
        let height = device.height * horizontal + device.width * vertical
        return min(viewport.width / width, viewport.height / height)
    }

    func body(content: Content) -> some View {
        // Apply both values in one transform. SwiftUI can otherwise
        // coalesce the zero-to-zero rotation of the nested effects.
        let radians = rotation * .pi / 180
        let fit = scale
        let transform = CGAffineTransform(rotationAngle: radians).scaledBy(x: fit, y: fit)
        return content
            .transformEffect(CGAffineTransform(translationX: -device.width / 2, y: -device.height / 2)
                .concatenating(transform)
                .concatenating(CGAffineTransform(translationX: device.width / 2, y: device.height / 2)))
            .allowsHitTesting(abs(residual) < (rotatesSurface ? 0.5 : 0.01))
    }
}
