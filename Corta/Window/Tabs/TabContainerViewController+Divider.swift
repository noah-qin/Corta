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
import CortaTerminal
import QuartzCore

extension TabContainerViewController {
    /// Interactive resize handle residing in the `8pt` gutter between the
    /// terminal split and the simulator sidebar.
    final class SidebarResizeDividerView: NSView {
        var currentWidth: (() -> CGFloat)?
        var onDrag: ((CGFloat) -> Void)?
        var onEndDrag: (() -> Void)?
        var onDoubleClick: (() -> Void)?

        private var isHovered = false
        private var dragStart: (x: CGFloat, width: CGFloat)?
        private var isDragging: Bool { dragStart != nil }
        private var escapeMonitor: Any?
        private var trackingArea: NSTrackingArea?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard isHovered || isDragging else { return }
            let pillWidth: CGFloat = 3
            let pillHeight: CGFloat = min(36, max(12, bounds.height - 16))
            let rect = NSRect(
                x: (bounds.width - pillWidth) / 2,
                y: (bounds.height - pillHeight) / 2,
                width: pillWidth,
                height: pillHeight)
            let path = NSBezierPath(roundedRect: rect, xRadius: pillWidth / 2, yRadius: pillWidth / 2)
            NSColor.labelColor.withAlphaComponent(isDragging ? 0.34 : 0.22).setFill()
            path.fill()
        }

        override func mouseDown(with event: NSEvent) {
            finishDrag()
            if event.clickCount == 2 { onDoubleClick?(); return }
            guard let window else { return }
            let width = currentWidth?() ?? SimulatorSidebarViewController.defaultWidth
            dragStart = (event.locationInWindow.x, width)
            needsDisplay = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(interrupted), name: NSWindow.didResignKeyNotification, object: window)
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let start = self.dragStart, event.window === self.window,
                    event.keyCode == 53 else { return event }
                self.onDrag?(start.width)
                self.finishDrag()
                return nil
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = dragStart else { return }
            onDrag?(start.width + start.x - event.locationInWindow.x)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            finishDrag()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { finishDrag() }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func interrupted() { finishDrag() }

        private func finishDrag() {
            guard isDragging else { return }
            dragStart = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            window?.invalidateCursorRects(for: self)
            onEndDrag?()
            needsDisplay = true
        }
    }
}
