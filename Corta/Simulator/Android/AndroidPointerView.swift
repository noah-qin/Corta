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

    func pixel(_ point: CGPoint, udid: String) -> (x: Int, y: Int) {
        let redirect = AndroidEmulatorManager.cachedGeometry(for: udid)?.displayID != nil
        return pixel(point, panel: modeSize ?? AndroidEmulatorManager.primaryPanelSize(for: udid), redirect: redirect)
    }

    /// Folded dual-panel devices redirect display 0 to the cover. The
    /// controller normalizes by the full LCD before routing to that panel.
    /// Only a crop on a single panel needs the region origin added here.
    func pixel(_ point: CGPoint, panel: CGSize, redirect: Bool = false) -> (x: Int, y: Int) {
        let rect = (redirect ? nil : folded) ?? CGRect(origin: .zero, size: panel)
        let pixel = AndroidEmulatorManager.panelPixel(natural(point), size: rect.size)
        return (pixel.x + Int(rect.minX), pixel.y + Int(rect.minY))
    }
}

/// One wheel click is 120 emulator units. Retain fractional trackpad input
/// while a previous delivery is in flight, with at most one pending batch.
nonisolated struct AndroidWheel {
    let serial: String
    let panel: UInt64?
    let point: CGPoint
    var dx: CGFloat
    var dy: CGFloat

    func arguments(size: CGSize) -> [String] {
        let pixel = AndroidEmulatorManager.panelPixel(point, size: size)
        var args = ["mouse", "scroll", "\(pixel.x)", "\(pixel.y)"]
        if dx != 0 { args += ["--axis", "HSCROLL,\(-dx / 120)"] }
        if dy != 0 { args += ["--axis", "VSCROLL,\(dy / 120)"] }
        return args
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
        private typealias Manager = AndroidEmulatorManager
        var udid = "" {
            willSet { if newValue != udid { releaseInput(); wheelRoute = nil } }
        }
        var display = AndroidEmulatorMessages.Display() {
            willSet { if newValue != display { releaseInput() } }
        }
        var zoomed = false {
            willSet { if newValue != zoomed { releaseInput() } }
        }
        var onTouch: ((CGPoint, SimulatorHIDBridge.TouchPhase) -> Void)?
        private var multi = false
        private var magnifying = false
        private var moves = 0
        private var downTime: TimeInterval = 0
        private var glide: Task<Void, Never>?
        private var dragging = false
        private var lastPoint = CGPoint.zero
        private var secondary: (x: Int, y: Int)?
        private var wheelRoute: (serial: String, shell: Bool)?
        private var wheelTask: Task<Void, Never>?
        private(set) var pendingWheel: AndroidWheel?
        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.command) else { super.mouseDown(with: event); return }
            releaseInput()
            guard !magnifying else { return }
            moves = 0
            downTime = event.timestamp
            SimulatorFrameTrace.event("event \(event.timestamp)")
            multi = event.modifierFlags.contains(.option)
            dragging = true
            touch(event, .began)
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragging, !magnifying, glide == nil else { return }
            moves += 1
            touch(event, .moved)
        }

        override func mouseUp(with event: NSEvent) {
            guard dragging, !magnifying, glide == nil else { return }
            let end = position(event)
            let start = lastPoint
            let samples = AndroidPointerSamples.interpolate(from: start, to: end, bounds: bounds.size,
                                                            moves: moves, elapsed: event.timestamp - downTime)
            if !multi, !samples.isEmpty {
                glide = Task { [weak self] in
                    for sample in samples {
                        guard let self, self.dragging, !Task.isCancelled else { return }
                        self.lastPoint = sample
                        self.touch(self.lastPoint, .moved)
                        try? await Task.sleep(for: .milliseconds(6))
                    }
                    guard !Task.isCancelled else { return }
                    self?.releaseInput()
                }
            } else {
                if end != lastPoint { touch(end, .moved) }
                dragging = false
                touch(end, .ended)
            }
        }

        private func position(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: min(1, max(0, point.x / max(1, bounds.width))),
                           y: min(1, max(0, point.y / max(1, bounds.height))))
        }

        private func touch(_ event: NSEvent, _ phase: SimulatorHIDBridge.TouchPhase) {
            lastPoint = position(event)
            touch(lastPoint, phase)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { releaseInput() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window, let scroll = enclosingScrollView else { return }
            center.addObserver(self, selector: #selector(willZoom),
                               name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
            center.addObserver(self, selector: #selector(didZoom),
                               name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
            center.addObserver(self, selector: #selector(releaseInput),
                               name: NSWindow.didResignKeyNotification, object: window)
        }

        @objc private func willZoom() { releaseInput(); magnifying = true }
        @objc private func didZoom() { magnifying = false }

        @objc private func releaseInput() {
            cancelWheel()
            glide?.cancel()
            glide = nil
            if dragging {
                dragging = false
                touch(lastPoint, .ended)
            }
            if let point = secondary {
                secondary = nil
                send(.mouse(x: point.x, y: point.y, buttons: 0))
            }
        }

        private func touch(_ point: CGPoint, _ phase: SimulatorHIDBridge.TouchPhase) {
            guard multi else { onTouch?(point, phase); return }
            let a = display.pixel(point, udid: udid)
            let b = display.pixel(CGPoint(x: 1 - point.x, y: 1 - point.y), udid: udid)
            let pressed = phase != .ended
            func contacts(_ down: Bool) -> [UInt8] {
                AndroidEmulatorMessages.touch(x: a.x, y: a.y, pressed: down)
                    + AndroidEmulatorMessages.touch(x: b.x, y: b.y, pressed: down, id: 1)
            }
            send(.contacts(contacts(pressed), release: pressed ? contacts(false) : nil))
        }

        override func rightMouseDown(with event: NSEvent) { mouse(event, buttons: 2) }
        override func rightMouseDragged(with event: NSEvent) { mouse(event, buttons: 2) }
        override func rightMouseUp(with event: NSEvent) { mouse(event, buttons: 0) }

        override func scrollWheel(with event: NSEvent) {
            if magnifying { return }
            if zoomed { super.scrollWheel(with: event); return }
            guard let serial = Manager.cachedSerial(for: udid) else { return }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 120
            enqueueWheel(AndroidWheel(
                serial: serial, panel: Manager.cachedGeometry(for: udid)?.displayID, point: position(event),
                dx: event.scrollingDeltaX * scale, dy: event.scrollingDeltaY * scale))
        }

        private func cancelWheel() {
            wheelTask?.cancel()
            wheelTask = nil
            pendingWheel = nil
        }

        func enqueueWheel(_ event: AndroidWheel) {
            guard event.dx.isFinite, event.dy.isFinite, event.point.x.isFinite, event.point.y.isFinite,
                event.dx != 0 || event.dy != 0 else { return }
            var next = event
            if let previous = pendingWheel, previous.serial == event.serial, previous.panel == event.panel {
                next.dx += previous.dx
                next.dy += previous.dy
            }
            let limit: CGFloat = 120 * 24
            next.dx = min(limit, max(-limit, next.dx))
            next.dy = min(limit, max(-limit, next.dy))
            pendingWheel = next
            guard wheelTask == nil else { return }
            wheelTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                defer {
                    if !Task.isCancelled {
                        self.pendingWheel = nil
                        self.wheelTask = nil
                    }
                }
                while let batch = self.pendingWheel, !Task.isCancelled {
                    do { try await self.deliverWheel(batch) } catch { return }
                }
            }
        }

        private func deliverWheel(_ batch: AndroidWheel) async throws {
            let serial = batch.serial
            guard Manager.cachedSerial(for: udid) == serial else { throw CancellationError() }
            if wheelRoute?.serial != serial {
                let shell = try await Manager.useShellWheel(serial: serial)
                try Task.checkCancellation()
                wheelRoute = (serial, shell)
            }
            let size: CGSize?
            if wheelRoute?.shell == true {
                // Shell input uses the current logical viewport, including rotation and the cover.
                size = try await Manager.resolveDisplayPixelSize(serial: serial, udid: udid, hint: nil)
                guard let name = Manager.avdName(from: udid),
                    try await Manager.runningAVDName(serial) == name else { throw CancellationError() }
            } else {
                size = nil
            }
            try Task.checkCancellation()
            guard Manager.cachedSerial(for: udid) == serial,
                let event = pendingWheel, event.serial == serial, event.panel == batch.panel,
                Manager.cachedGeometry(for: udid)?.displayID == event.panel
            else { throw CancellationError() }
            pendingWheel = nil
            guard event.dx != 0 || event.dy != 0 else { return }
            if let size {
                // Never replay an uncertain shell result through the stream.
                try await Manager.runADBInput(serial: serial, event.arguments(size: size))
            } else {
                let point = display.pixel(event.point, udid: udid)
                AndroidEmulatorInput.shared.send(serial: serial, .mouse(x: point.x, y: point.y, buttons: 0))
                AndroidEmulatorInput.shared.send(serial: serial, .wheel(dx: Int(event.dx), dy: Int(event.dy)))
            }
        }

        private func mouse(_ event: NSEvent, buttons: Int) {
            guard !magnifying else { return }
            let point = display.pixel(position(event), udid: udid)
            secondary = buttons == 0 ? nil : point
            send(.mouse(x: point.x, y: point.y, buttons: buttons))
        }

        private func send(_ event: AndroidEmulatorInput.Event) {
            guard let serial = AndroidEmulatorManager.cachedSerial(for: udid) else { return }
            AndroidEmulatorInput.shared.send(serial: serial, event)
        }
    }
}
