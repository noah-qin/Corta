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

/// CoreDevice can report an angle seconds before DeviceKit has projected a
/// screen onto the chassis. Starting an animation then can strand its camera
/// edge-on during setup. Observe only this preview's own layer tree. No HID
/// event, image readback or duplicate DeviceView is needed to prepare it.
struct SimulatorDuoPreparation: NSViewRepresentable {
    let model: SimulatorSidebarModel
    let udid: String

    final class Coordinator {
        var preparation: Task<Void, Never>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let marker = NSView(frame: .zero)
        context.coordinator.preparation = Task { @MainActor [weak marker, weak model, udid] in
            let deadline = ContinuousClock.now + .seconds(8)
            var visibleSince: ContinuousClock.Instant?
            while !Task.isCancelled, let model, model.nativeDisplayID == udid, let marker {
                let now = ContinuousClock.now
                let screens = model.chromeProfile.displays.map(\.logicalSize)
                let root = marker.enclosingScrollView?.documentView?.layer
                let visible = root.map { Self.hasVisibleScreen(in: $0, sizes: screens) } ?? false
                if !visible { visibleSince = nil }
                if visible && visibleSince == nil { visibleSince = now }
                // Allow the first projection to commit. A framework version
                // with different layer geometry must still get its controls.
                let stable = visibleSince.map { now - $0 >= .milliseconds(120) } ?? false
                if stable || now >= deadline {
                    SimulatorFrameTrace.event("canvas-ready \(stable) \(ProcessInfo.processInfo.systemUptime)")
                    model.nativeCanvasReady = true
                    return
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        return marker
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.preparation?.cancel()
    }

    static func hasVisibleScreen(in layer: CALayer, sizes: [CGSize]) -> Bool {
        guard !layer.isHidden, layer.opacity > 0, !sizes.isEmpty else { return false }
        let bounds = layer.bounds.size
        // DeviceKit can present the 669 × 951 inner screen on a 626 × 890
        // mesh. Require uniform scaling within a point of rounding and a
        // near-native size to exclude small icons and the surrounding canvas.
        if sizes.contains(where: { size in
            guard size.width > 0, size.height > 0 else { return false }
            let scale = bounds.height / size.height
            return (0.85...1.05).contains(scale) && abs(bounds.width - size.width * scale) < 1
        }) { return true }
        return layer.sublayers?.contains { hasVisibleScreen(in: $0, sizes: sizes) } ?? false
    }
}
