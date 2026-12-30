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

extension EnvironmentValues {
    @Entry var simulatorMagnifying = false
}

/// Claim a host pan before hit-testing the SwiftUI, Android or DeviceKit
/// document. The initial decision owns the gesture until mouse-up.
final class SimulatorViewport: NSScrollView {
    private var panStart: (pointer: CGPoint, origin: CGPoint)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
            event.window === window, magnification > 1,
            !event.modifierFlags.contains(.command),
            CGEventSource.keyState(.combinedSessionState, key: 49),
            target === contentView || target.isDescendant(of: contentView) else { return target }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard magnification > 1, CGEventSource.keyState(.combinedSessionState, key: 49) else {
            super.mouseDown(with: event)
            return
        }
        panStart = (event.locationInWindow, contentView.bounds.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = panStart else { super.mouseDragged(with: event); return }
        guard magnification > 1 else { panStart = nil; return }
        let origin = Self.panOrigin(from: start.origin, pointer: start.pointer, to: event.locationInWindow,
                                    scale: magnification, flipped: contentView.isFlipped)
        let proposed = CGRect(origin: origin, size: contentView.bounds.size)
        contentView.scroll(to: contentView.constrainBoundsRect(proposed).origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        guard panStart != nil else { super.mouseUp(with: event); return }
        panStart = nil
    }

    static func panOrigin(from origin: CGPoint, pointer: CGPoint, to target: CGPoint,
                          scale: CGFloat, flipped: Bool) -> CGPoint {
        CGPoint(x: origin.x + (pointer.x - target.x) / scale,
                y: origin.y + (pointer.y - target.y) * (flipped ? -1 : 1) / scale)
    }
}

/// AppKit owns magnification and panning. The hosted device keeps the
/// same identity while zooming, so the native renderer stays attached.
struct SimulatorScrollView<Content: View>: NSViewRepresentable {
    @Binding var zoom: CGFloat
    @Binding var magnifying: Bool
    let size: CGSize
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SimulatorViewport()
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 2
        let document = NSHostingView(rootView: content())
        document.sizingOptions = []
        document.setFrameSize(size)
        scroll.documentView = document
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.zoomAtPointer))
        click.numberOfClicksRequired = 2
        click.delegate = context.coordinator
        scroll.addGestureRecognizer(click)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.willZoom),
            name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.didZoom),
            name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
        return scroll
    }

    func makeCoordinator() -> Coordinator { Coordinator($zoom, $magnifying) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        size
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSHostingView<Content> else { return }
        view.rootView = content()
        if view.frame.size != size {
            view.setFrameSize(size)
            let clip = scroll.contentView
            let origin = clip.constrainBoundsRect(clip.bounds).origin
            if origin != clip.bounds.origin {
                clip.scroll(to: origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
        if !context.coordinator.isMagnifying && !scroll.inLiveResize && abs(scroll.magnification - zoom) > 0.001 {
            scroll.setMagnification(zoom, centeredAt: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        }
    }

    final class Coordinator: NSObject, NSGestureRecognizerDelegate {
        let zoom: Binding<CGFloat>
        let magnifying: Binding<Bool>
        var isMagnifying: Bool { magnifying.wrappedValue }
        init(_ zoom: Binding<CGFloat>, _ magnifying: Binding<Bool>) {
            self.zoom = zoom
            self.magnifying = magnifying
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
            NSEvent.modifierFlags.contains(.command)
        }

        @objc func zoomAtPointer(_ sender: NSClickGestureRecognizer) {
            guard let scroll = sender.view as? NSScrollView, let doc = scroll.documentView else { return }
            let scale: CGFloat = scroll.magnification > 1 ? 1 : 2
            scroll.setMagnification(scale, centeredAt: sender.location(in: doc))
            zoom.wrappedValue = scale
        }

        @objc func willZoom(_ note: Notification) {
            magnifying.wrappedValue = true
        }

        @objc func didZoom(_ note: Notification) {
            magnifying.wrappedValue = false
            if let scroll = note.object as? NSScrollView { zoom.wrappedValue = scroll.magnification }
        }
    }
}
