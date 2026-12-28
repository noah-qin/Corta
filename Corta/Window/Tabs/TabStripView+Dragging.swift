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

// MARK: - Dragging: reorder, tear off, edge scroll

extension TabStripView {
    /// A tab under the pointer: where the press began, and whether it has
    /// moved far enough to be a drag rather than a click.
    struct Drag {
        var index: Int
        var start: NSPoint
        var moved = false
        /// Pulled off the strip: a preview follows the pointer, and letting
        /// go moves the tab to another window or a window of its own.
        var tornOff = false
        /// The last pointer position, in strip coordinates, for the edge
        /// scroll to re-place the tab as the row moves under it.
        var point: NSPoint = .zero
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let source = sender.draggingSource as? TabStripView,
              source.dragSession != nil, source.drag != nil, window?.isOnActiveSpace == true,
              sender.draggingSourceOperationMask.contains(.move) else { return [] }
        return .move
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // Commit once in the source's endedAt callback after AppKit releases the preview.
        draggingUpdated(sender) == .move
    }

    /// The press that started a drag has nowhere to end once the window goes.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { cancelDrag() }
    }

    /// Lets go of a drag whose tab closed or whose window went: no mouse-up
    /// will come here, so nothing else would take the preview off the screen.
    func cancelDrag() {
        drag = nil
        stopEdgeScroll()
        hideDragPreview()
        needsLayout = true
    }

    func itemMouseDown(_ index: Int, event: NSEvent) {
        guard views.indices.contains(index) else { return }
        if event.clickCount == 2 {
            views[index].beginRename()
            return
        }
        delegate?.tabStrip(self, select: index)
        drag = Drag(index: index, start: convert(event.locationInWindow, from: nil))
    }

    /// How far off the strip, up or down, a tab is pulled before it tears
    /// off for another window.
    private static let tearDistance: CGFloat = 24

    func itemMouseDragged(_ event: NSEvent) {
        guard var current = drag, views.indices.contains(current.index) else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !current.moved, abs(point.x - current.start.x) < 4, abs(point.y - current.start.y) < 4 { return }
        if dragKeyMonitor == nil {
            dragKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.drag?.moved == true, event.keyCode == 53,
                    event.window === self.window else { return event }
                let nativeSession = self.dragSession != nil
                self.cancelDrag()
                // Let AppKit dismiss its own drag image on Escape as well.
                return nativeSession ? event : nil
            }
        }
        current.moved = true
        current.point = point
        let off = point.y < -Self.tearDistance || point.y > bounds.height + Self.tearDistance
        current.tornOff = off
        drag = current
        if off {
            stopEdgeScroll()
            if dragSession == nil { beginTearOff(views[current.index], event: event) }
            needsLayout = true
            return
        }
        placeDraggedTab()
        updateEdgeScroll(at: point)
    }

    /// The dragged tab under the pointer, swapping with the neighbour its
    /// centre has crossed into. In the row's own coordinates, scrolled by
    /// `offset`.
    private func placeDraggedTab() {
        guard var current = drag, views.indices.contains(current.index) else { return }
        let view = views[current.index]
        let width = slotWidth
        var frame = view.frame
        frame.origin.x = min(max(0, current.point.x + offset - width / 2), width * CGFloat(views.count - 1)) - offset
        view.frame = frame
        addSubview(view, positioned: .above, relativeTo: nil)
        let target = max(0, min(views.count - 1, Int((frame.midX + offset) / width)))
        if target != current.index {
            let moving = views.remove(at: current.index)
            views.insert(moving, at: target)
            delegate?.tabStrip(self, move: current.index, to: target)
            current.index = target
            drag = current
        }
        needsLayout = true
    }

    /// Held at a faded edge of an overflowing row, the dragged tab scrolls
    /// it, so a tab can be carried to a place that was out of view.
    private func updateEdgeScroll(at point: NSPoint) {
        guard Self.edgeVelocity(x: point.x, width: bounds.width) != 0, maximumOffset > 0 else {
            stopEdgeScroll()
            return
        }
        guard edgeScroll == nil else { return }
        edgeScroll = AnimationDisplayLink(view: self) { [weak self] delta in
            guard let self, let current = self.drag, !current.tornOff,
                  self.window?.occlusionState.contains(.visible) == true,
                  self.window?.isOnActiveSpace == true, !self.isHiddenOrHasHiddenAncestor else {
                self?.stopEdgeScroll()
                return
            }
            let speed = Self.edgeVelocity(x: current.point.x, width: self.bounds.width)
            let next = min(max(0, self.offset + speed * min(delta, 0.05)), self.maximumOffset)
            guard speed != 0, next != self.offset else {
                self.stopEdgeScroll()
                return
            }
            self.offset = next
            self.placeDraggedTab()
            self.layoutSubtreeIfNeeded()
        }
    }

    static func edgeVelocity(x: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 2 * fadeWidth else { return 0 }
        let distance = min(x, width - x)
        guard distance < fadeWidth else { return 0 }
        let pressure = min(1, 1 - distance / fadeWidth)
        let speed = 80 + 400 * pressure * pressure
        return x < fadeWidth ? -speed : speed
    }

    func stopEdgeScroll() {
        edgeScroll?.invalidate()
        edgeScroll = nil
    }

    func itemMouseUp(at point: NSPoint = NSEvent.mouseLocation) {
        let ended = drag
        drag = nil
        stopEdgeScroll()
        hideDragPreview()
        if let ended, ended.tornOff, items.indices.contains(ended.index) {
            delegate?.tabStrip(self, drop: ended.index, atScreenPoint: point)
        }
        needsLayout = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.allowsImplicitAnimation = true
            layoutSubtreeIfNeeded()
        }
    }

    /// Where a tab dropped at `point`, in screen coordinates, would go
    /// among this strip's tabs; nil when the point is not over the strip.
    func insertionIndex(atScreenPoint point: NSPoint) -> Int? {
        guard let window, !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let bounds = self.bounds.insetBy(dx: 0, dy: -Self.tearDistance)
        guard bounds.contains(local) else { return nil }
        let width = max(slotWidth, 1)
        return max(0, min(views.count, Int(((local.x + offset) / width).rounded())))
    }

    private func beginTearOff(_ view: TabItemView, event: NSEvent) {
        let size = view.bounds.isEmpty ? NSSize(width: 100, height: Self.height) : view.bounds.size
        let image = NSImage(size: size)
        if !view.bounds.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            rep.size = size
            image.addRepresentation(rep)
        } else if let fallback = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) {
            image.addRepresentations(fallback.representations)
        }
        let token = NSPasteboardItem()
        token.setData(Data(), forType: Self.pasteboardType)
        let item = NSDraggingItem(pasteboardWriter: token)
        let point = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                     width: size.width, height: size.height), contents: image)
        view.alphaValue = 0.35
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
        dragSession = session
    }

    func hideDragPreview() {
        if let dragKeyMonitor { NSEvent.removeMonitor(dragKeyMonitor) }
        dragKeyMonitor = nil
        dragSession = nil
        for view in views where view.alphaValue < 1 { view.alphaValue = 1 }
    }
}

extension TabStripView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard session === dragSession, let window, var current = drag else { return }
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        current.point = point
        current.tornOff = !window.isOnActiveSpace || !bounds.insetBy(dx: 0, dy: -Self.tearDistance).contains(point)
        drag = current
        if current.tornOff {
            stopEdgeScroll()
        } else {
            placeDraggedTab()
            updateEdgeScroll(at: point)
        }
        needsLayout = true
    }

    func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        guard session === dragSession else { return }
        if !operation.contains(.move),
           NSEvent.pressedMouseButtons & 1 != 0 || NSApp.currentEvent?.type == .keyDown {
            cancelDrag()
            needsLayout = true
            return
        }
        draggingSession(session, movedTo: screenPoint)
        itemMouseUp(at: screenPoint)
    }
}
