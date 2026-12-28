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

/// AppKit owns magnification and panning. The hosted device keeps the
/// same identity while zooming, so the native renderer stays attached.
struct SimulatorScrollView<Content: View>: NSViewRepresentable {
    @Binding var zoom: CGFloat
    let size: CGSize
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 2
        scroll.documentView = NSHostingView(rootView: content())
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

    func makeCoordinator() -> Coordinator { Coordinator($zoom) }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSHostingView<Content> else { return }
        view.rootView = content()
        view.setFrameSize(size)
        if !context.coordinator.isMagnifying && !scroll.inLiveResize && abs(scroll.magnification - zoom) > 0.001 {
            scroll.setMagnification(zoom, centeredAt: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        }
    }

    final class Coordinator: NSObject, NSGestureRecognizerDelegate {
        let zoom: Binding<CGFloat>
        private(set) var isMagnifying = false
        init(_ zoom: Binding<CGFloat>) { self.zoom = zoom }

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
            isMagnifying = true
        }

        @objc func didZoom(_ note: Notification) {
            isMagnifying = false
            if let scroll = note.object as? NSScrollView { zoom.wrappedValue = scroll.magnification }
        }
    }
}
