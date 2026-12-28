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
        private var isDragging = false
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
            if event.clickCount == 2 {
                onDoubleClick?()
                return
            }
            guard let window else { return }
            isDragging = true
            needsDisplay = true
            let startMouseX = event.locationInWindow.x
            let startWidth = currentWidth?() ?? SimulatorSidebarViewController.defaultWidth
            NSCursor.resizeLeftRight.push()
            defer {
                NSCursor.pop()
                NSCursor.arrow.set()
                window.invalidateCursorRects(for: self)
                isDragging = false
                onEndDrag?()
                needsDisplay = true
            }
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let deltaX = startMouseX - next.locationInWindow.x
                onDrag?(startWidth + deltaX)
                if next.type == .leftMouseUp { break }
            }
        }
    }
}
