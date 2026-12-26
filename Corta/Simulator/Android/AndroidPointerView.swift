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

nonisolated extension AndroidEmulatorMessages.Display {
    /// Input coordinates are in panel pixels before the emulator's image rotation.
    func natural(_ point: CGPoint) -> CGPoint {
        switch rotation {
        case 1: CGPoint(x: 1 - point.y, y: point.x)
        case 2: CGPoint(x: 1 - point.x, y: 1 - point.y)
        case 3: CGPoint(x: point.y, y: 1 - point.x)
        default: point
        }
    }

    func pixel(_ point: CGPoint, panel: CGSize) -> (x: Int, y: Int) {
        let rect = folded ?? CGRect(origin: .zero, size: panel)
        let pixel = AndroidEmulatorManager.panelPixel(natural(point), size: rect.size)
        return (pixel.x + Int(rect.minX), pixel.y + Int(rect.minY))
    }
}

/// Primary drag is touch, Option adds a mirrored contact, secondary
/// click is mouse input. When zoomed the scroll view owns wheel gestures.
struct AndroidPointerView: NSViewRepresentable {
    let udid: String
    let model: SimulatorSidebarModel

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.udid = udid
        view.display = model.androidDisplay
        view.zoomed = model.zoom > 1
        view.onTouch = model.onTouch
    }

    final class Surface: NSView {
        var udid = ""
        var display = AndroidEmulatorMessages.Display()
        var zoomed = false
        var onTouch: ((CGPoint, SimulatorHIDBridge.TouchPhase) -> Void)?
        private var multi = false
        private var dragging = false
        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.command) else { super.mouseDown(with: event); return }
            multi = event.modifierFlags.contains(.option)
            dragging = true
            touch(event, .began)
        }

        override func mouseDragged(with event: NSEvent) {
            if dragging { touch(event, .moved) }
        }

        override func mouseUp(with event: NSEvent) {
            if dragging { touch(event, .ended) }
            dragging = false
        }

        private func position(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: min(1, max(0, point.x / max(1, bounds.width))),
                           y: min(1, max(0, point.y / max(1, bounds.height))))
        }

        private func touch(_ event: NSEvent, _ phase: SimulatorHIDBridge.TouchPhase) {
            let point = position(event)
            guard multi else { onTouch?(point, phase); return }
            let panel = AndroidEmulatorManager.panelSize(for: udid)
            let a = display.pixel(point, panel: panel)
            let b = display.pixel(CGPoint(x: 1 - point.x, y: 1 - point.y), panel: panel)
            let pressed = phase != .ended
            send(.contacts(AndroidEmulatorMessages.touch(x: a.x, y: a.y, pressed: pressed)
                + AndroidEmulatorMessages.touch(x: b.x, y: b.y, pressed: pressed, id: 1)))
        }

        override func rightMouseDown(with event: NSEvent) { mouse(event, buttons: 2) }
        override func rightMouseDragged(with event: NSEvent) { mouse(event, buttons: 2) }
        override func rightMouseUp(with event: NSEvent) { mouse(event, buttons: 0) }

        override func scrollWheel(with event: NSEvent) {
            if zoomed { super.scrollWheel(with: event); return }
            mouse(event, buttons: 0)
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 120
            send(.wheel(dx: Int(event.scrollingDeltaX * scale), dy: Int(event.scrollingDeltaY * scale)))
        }

        private func mouse(_ event: NSEvent, buttons: Int) {
            let point = display.pixel(position(event), panel: AndroidEmulatorManager.panelSize(for: udid))
            send(.mouse(x: point.x, y: point.y, buttons: buttons))
        }

        private func send(_ event: AndroidEmulatorInput.Event) {
            guard let serial = AndroidEmulatorManager.cachedSerial(for: udid) else { return }
            AndroidEmulatorInput.shared.send(serial: serial, event)
        }
    }
}
