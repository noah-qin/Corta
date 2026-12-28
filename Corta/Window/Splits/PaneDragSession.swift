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

/// One drag of a pane's header. Nothing moves until the drop: until then only a
/// preview is drawn, so a cancel leaves every child's size alone, whichever tab
/// it ended up showing on the way.
@MainActor
final class PaneDragSession: NSObject, NSDraggingSource {
    enum Over: Equatable {
        case nothing
        case pane(PaneDropPlan.Target<ObjectIdentifier>)
        case tab(String)
    }

    /// How long over another tab before that tab shows.
    private static let dwell: TimeInterval = 0.6

    private let pane: TerminalPaneViewController
    private let controller: TerminalWindowController
    private let sourceTab: TerminalTab
    private let window: NSWindow
    private let preview = PaneDropPreviewView()
    private(set) var over: Over = .nothing
    private var dwellTab: String?
    private var dwellStart: TimeInterval = 0

    init?(pane: TerminalPaneViewController, controller: TerminalWindowController) {
        guard let window = controller.window, window.attachedSheet == nil, let sourceTab = pane.splitController?.tab
        else { return nil }
        self.pane = pane
        self.controller = controller
        self.sourceTab = sourceTab
        self.window = window
    }

    private weak var surface: PaneDropSurface?
    private var dwellTask: Task<Void, Never>?

    private var abandoned = false

    @objc private func spaceChanged(_ note: Notification) {
        guard !window.isOnActiveSpace else { return }
        abandoned = true
        dwellTask?.cancel()
        dwellTab = nil
        over = .nothing
        clearPreview()
        surface?.session = nil
        surface?.removeFromSuperview()
    }

    func track(from event: NSEvent, source: NSView) {
        guard let content = window.contentView else { return }
        let target = PaneDropSurface(frame: content.bounds)
        target.autoresizingMask = [.width, .height]
        target.session = self
        target.registerForDraggedTypes([PaneDropSurface.type])
        content.addSubview(target, positioned: .above, relativeTo: nil)
        surface = target
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged(_:)),
                name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        begin()
        let token = NSPasteboardItem()
        token.setData(Data(), forType: PaneDropSurface.type)
        let item = NSDraggingItem(pasteboardWriter: token)
        let point = source.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 10, y: point.y - 8, width: 20, height: 16),
                              contents: NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil))
        let session = source.beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
        -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard !abandoned, window.isOnActiveSpace, !pane.didTeardown else { return }
        let point = window.convertPoint(fromScreen: screenPoint)
        update(atWindowPoint: point)
        dwellTask?.cancel()
        guard dwellTab != nil else { return }
        dwellTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.dwell)) } catch { return }
            guard let self, !self.abandoned, self.window.isOnActiveSpace, !self.pane.didTeardown else { return }
            self.update(atWindowPoint: point)
        }
    }

    func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        dwellTask?.cancel()
        surface?.session = nil
        surface?.removeFromSuperview()
        guard !abandoned, window.isOnActiveSpace else { return clearPreview() }
        guard operation.contains(.move), !pane.didTeardown, window.attachedSheet == nil else {
            cancel()
            return
        }
        update(atWindowPoint: window.convertPoint(fromScreen: screenPoint))
        finish()
    }

    func begin() {
        guard let content = window.contentView else { return }
        preview.frame = .zero
        preview.isHidden = true
        content.addSubview(preview, positioned: .above, relativeTo: nil)
    }

    /// The panes showing now, in `preview`'s space: one if the tab shown has a
    /// zoomed pane, and not the dragged pane's siblings hidden behind a zoom.
    private var visiblePanes: [TerminalPaneViewController] {
        guard let split = controller.selectedTab?.split else { return [] }
        return split.zoomedPane.map { [$0] } ?? split.panes
    }

    func update(atWindowPoint point: NSPoint, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !abandoned, !pane.didTeardown, let content = window.contentView else { return }
        let tabs = controller.tabs
        if let index = controller.tabStrip.tabIndex(atWindowPoint: point), tabs.indices.contains(index) {
            let tab = tabs[index]
            over = tab === pane.splitController?.tab ? .nothing : .tab(tab.id)
            if tab !== controller.selectedTab {
                if dwellTab != tab.id {
                    dwellTab = tab.id
                    dwellStart = now
                } else if now - dwellStart >= Self.dwell {
                    controller.selectTab(tab)
                    dwellTab = nil
                }
            } else {
                // Re-entering the previous target must start a fresh dwell.
                dwellTab = nil
            }
            controller.tabStrip.highlightDropTarget(over == .nothing ? nil : index)
            preview.isHidden = true
            return
        }
        dwellTab = nil
        controller.tabStrip.highlightDropTarget(nil)
        let local = content.convert(point, from: nil)
        let panes = visiblePanes.map { (id: ObjectIdentifier($0), frame: $0.view.convert($0.view.bounds, to: content)) }
        let planned = PaneDropPlan.target(
            at: local, panes: panes, dragged: ObjectIdentifier(pane), minimum: pane.minimumContentSize,
            gap: PaneSurfaceView.gap)
        // A zoomed pane's real place is smaller than what shows, and measuring it
        // would mean unzooming, which a cancel could not take back. It can only swap.
        var plan = planned
        if controller.selectedTab?.split.zoomedPane != nil, case .edge(let id, _) = planned { plan = .center(id) }
        // Already on that side of it: letting go there would do nothing.
        if case .edge(let id, let direction) = plan, let other = paneShowing(id),
            let split = pane.splitController, other.splitController === split,
            split.tree.isBeside(pane.view, other.view, direction: direction) {
            plan = .none
        }
        over = plan == .none ? .nothing : .pane(plan)
        switch plan {
        case .none:
            preview.isHidden = true
        case .center(let id):
            show(panes.first { $0.id == id }?.frame)
        case .edge(let id, let direction):
            show(landingArea(of: id, among: panes).map { PaneDropPlan.previewFrame(of: $0, direction: direction) })
        }
    }

    /// What the drop divides: the pane, or if the dragged pane is the other half
    /// of its split, the whole split, which that pane grows into as this one leaves.
    private func landingArea(
        of id: ObjectIdentifier, among panes: [(id: ObjectIdentifier, frame: CGRect)]
    ) -> CGRect? {
        if let other = paneShowing(id), let parent = other.view.superview as? NSSplitView,
            pane.view.superview === parent, let content = window.contentView {
            return parent.convert(parent.bounds, to: content)
        }
        return panes.first { $0.id == id }?.frame
    }

    /// Where the preview stands now, nil when it does not show.
    var previewFrame: NSRect? { preview.isHidden ? nil : preview.frame }

    private func show(_ frame: NSRect?) {
        guard let frame else { return }
        preview.frame = frame.insetBy(dx: 2, dy: 2)
        preview.isHidden = false
    }

    private func clearPreview() {
        dwellTask?.cancel()
        dwellTask = nil
        dwellTab = nil
        preview.removeFromSuperview()
        controller.tabStrip.highlightDropTarget(nil)
    }

    /// The tab it started in shows again, and the pane has the keyboard: a tab
    /// shown on the way was only ever a look.
    func cancel() {
        clearPreview()
        guard !pane.didTeardown else { return }
        if controller.selectedTab !== sourceTab, controller.tabs.contains(where: { $0 === sourceTab }) {
            controller.selectTab(sourceTab)
        }
        if pane.view.window === window { pane.splitController?.takeFocus(pane) }
    }

    func finish() {
        clearPreview()
        guard !pane.didTeardown, let split = pane.splitController else { return }
        switch over {
        case .nothing:
            cancel()
        case .tab(let id):
            guard let target = controller.tabs.first(where: { $0.id == id }) else { return cancel() }
            split.noteFocus(pane)
            split.moveFocusedPane(to: target)
        case .pane(.none):
            cancel()
        case .pane(.center(let id)):
            guard let other = paneShowing(id) else { return cancel() }
            split.noteFocus(pane)
            split.swapFocusedPane(with: other)
        case .pane(.edge(let id, let direction)):
            guard let other = paneShowing(id) else { return cancel() }
            split.noteFocus(pane)
            split.moveFocusedPane(beside: other, direction: direction)
        }
        // A move refused (nothing beside, no room) leaves the tab it was left on.
        if pane.splitController?.tab !== controller.selectedTab { cancel() }
    }

    private func paneShowing(_ id: ObjectIdentifier) -> TerminalPaneViewController? {
        visiblePanes.first { ObjectIdentifier($0) == id }
    }
}

/// Restrict pane transfers to the window and source that started the drag.
private final class PaneDropSurface: NSView {
    static let type = NSPasteboard.PasteboardType("dev.noahqin.Corta.pane")
    var session: PaneDragSession?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource as? PaneDragSession === session ? .move : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let session, sender.draggingSource as? PaneDragSession === session else { return false }
        session.update(atWindowPoint: sender.draggingLocation)
        return true
    }
}

/// Where the pane would land. Never takes a click or the pointer.
final class PaneDropPreviewView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = CortaDesign.Radius.control
        layer?.borderWidth = 2
        updateLayerColors()
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayerColors()
    }

    private func updateLayerColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.2).cgColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }
}
