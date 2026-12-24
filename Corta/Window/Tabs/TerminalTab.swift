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

/// One tab of a terminal window (D30): its split view and the panes in it,
/// the identity restore keeps, and the title the user gave it. Its window
/// controller owns it and shows one tab at a time.
@MainActor
final class TerminalTab {
    let split: SplitViewController
    /// Survives a relaunch (`WindowState.id`); never derived from a title.
    var id = UUID().uuidString
    var workspaceTabID: UUID?
    var isWorkspaceImport = false
    weak var controller: TerminalWindowController?

    /// User-owned; terminal output never overwrites it. Part of the saved
    /// arrangement, so a rename is written like a move.
    var customTitle: String? {
        didSet {
            guard customTitle != oldValue else { return }
            if let controller {
                (NSApp.delegate as? AppDelegate)?.noteLayoutChanged(for: controller)
            } else {
                (NSApp.delegate as? AppDelegate)?.noteLayoutChanged()
            }
            controller?.refreshTabStrip()
            AgentDirectory.breadcrumbsChanged()
        }
    }

    /// The most urgent agent status among the tab's panes, and the first
    /// progress report, for the strip (`AgentDirectory.refreshTabs`).
    var agentStatus: ProgramStatus?
    var agentProgress: ProgramProgress?

    init(split: SplitViewController) {
        self.split = split
        split.tab = self
    }

    var isSelected: Bool { controller?.selectedTab === self }
    var window: NSWindow? { controller?.window }
}

/// The window's content: every tab's split view, stacked, one shown. The
/// others stay in the window, hidden, so their panes keep a window — for
/// titles, notifications and first responder — and their sessions run on.
final class TabContainerViewController: NSViewController {
    override func loadView() {
        view = WindowContentView(frame: NSRect(x: 0, y: 0, width: 480, height: 270))
    }

    private static let minSidebarWidth: CGFloat = 260
    private static let maxSidebarWidthCap: CGFloat = 680
    private static let minTerminalWidth: CGFloat = 320

    private(set) var simulatorSidebar: SimulatorSidebarViewController?
    private(set) var isSimulatorSidebarVisible = false

    private var portraitSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    private var landscapeSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultLandscapeWidth
    private var currentSidebarWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    private var isLandscapeSidebar = false
    private var sidebarPresentation: CGFloat = 0
    private var sidebarWidthTimer: Timer?
    private var sidebarPresentationTimer: Timer?
    private var onSidebarHidden: (() -> Void)?
    private var sidebarDivider: SidebarResizeDividerView?

    private var effectiveMinSidebarWidth: CGFloat {
        let available = view.bounds.width
        guard available > 0 else { return Self.minSidebarWidth }
        return min(Self.minSidebarWidth, max(180, floor(available * 0.45)))
    }

    private var maxSidebarWidth: CGFloat {
        let available = view.bounds.width
        guard available > 0 else { return Self.maxSidebarWidthCap }
        if available >= Self.minTerminalWidth + Self.minSidebarWidth {
            return min(Self.maxSidebarWidthCap, available - Self.minTerminalWidth)
        }
        return max(effectiveMinSidebarWidth, floor(available * 0.48))
    }

    var preferredSimulatorSidebarWidth: CGFloat {
        clampedSidebarWidth(currentSidebarWidth)
    }

    private func clampedSidebarWidth(_ raw: CGFloat) -> CGFloat {
        min(max(raw, effectiveMinSidebarWidth), maxSidebarWidth)
    }

    private var isSidebarRendered: Bool {
        isSimulatorSidebarVisible || sidebarPresentation > 0.001
    }

    private var sidebarWidth: CGFloat {
        guard isSidebarRendered else { return 0 }
        let active = clampedSidebarWidth(currentSidebarWidth)
        return min(max(0, active * sidebarPresentation), maxSidebarWidth)
    }

    var tabBounds: NSRect {
        NSRect(
            x: 0, y: 0,
            width: max(0, view.bounds.width - sidebarWidth),
            height: view.bounds.height)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutContent()
    }

    private func syncSidebarTargetWidths() {
        guard let sidebar = simulatorSidebar else { return }
        sidebar.syncSidebarWidths(
            portrait: clampedSidebarWidth(portraitSidebarWidth),
            landscape: clampedSidebarWidth(landscapeSidebarWidth))
    }

    private func layoutContent() {
        let bounds = tabBounds
        for case let child as SplitViewController in children {
            child.view.frame = bounds
        }
        let rendered = isSidebarRendered
        let activeWidth = clampedSidebarWidth(currentSidebarWidth)
        if let sidebar = simulatorSidebar {
            sidebar.view.isHidden = !rendered
            if rendered {
                sidebar.view.frame = NSRect(
                    x: view.bounds.width - activeWidth * sidebarPresentation,
                    y: 0,
                    width: activeWidth,
                    height: view.bounds.height)
                sidebar.view.alphaValue = min(1, max(0, sidebarPresentation * 2.2))
            } else {
                sidebar.view.alphaValue = 1
            }
        }
        if let divider = sidebarDivider {
            divider.isHidden = !(isSimulatorSidebarVisible && sidebarPresentation > 0.85)
            let topChrome = max(0, view.safeAreaInsets.top + PaneSurfaceView.margin - TerminalLayout.titlebarOverlap)
            divider.frame = NSRect(
                x: bounds.width - PaneSurfaceView.margin,
                y: PaneSurfaceView.margin,
                width: PaneSurfaceView.gap,
                height: max(0, view.bounds.height - PaneSurfaceView.margin - topChrome))
        }
        syncSidebarTargetWidths()
    }

    func setSimulatorSidebar(
        _ sidebar: SimulatorSidebarViewController,
        visible: Bool,
        animated: Bool = true,
        onHidden: (() -> Void)? = nil
    ) {
        if simulatorSidebar !== sidebar {
            simulatorSidebar?.view.removeFromSuperview()
            simulatorSidebar?.removeFromParent()
            simulatorSidebar = sidebar
            addChild(sidebar)
            sidebar.view.autoresizingMask = [.minXMargin, .height]
            view.addSubview(sidebar.view)
        }
        if sidebarDivider == nil {
            let divider = SidebarResizeDividerView()
            divider.currentWidth = { [weak self] in
                self?.preferredSimulatorSidebarWidth ?? SimulatorSidebarViewController.defaultWidth
            }
            divider.onDrag = { [weak self] proposed in
                guard let self else { return }
                self.cancelSidebarWidthAnimation()
                let clamped = self.clampedSidebarWidth(proposed)
                self.currentSidebarWidth = clamped
                if self.isLandscapeSidebar {
                    self.landscapeSidebarWidth = clamped
                } else {
                    self.portraitSidebarWidth = clamped
                }
                self.syncSidebarTargetWidths()
                self.layoutContent()
            }
            divider.onDoubleClick = { [weak self] in
                guard let self else { return }
                let target = self.isLandscapeSidebar
                    ? SimulatorSidebarViewController.defaultLandscapeWidth
                    : SimulatorSidebarViewController.defaultWidth
                if self.isLandscapeSidebar {
                    self.landscapeSidebarWidth = target
                } else {
                    self.portraitSidebarWidth = target
                }
                self.syncSidebarTargetWidths()
                self.animateSidebarWidth(to: target, animated: true)
            }
            sidebarDivider = divider
            view.addSubview(divider)
        } else if let divider = sidebarDivider {
            view.addSubview(divider, positioned: .above, relativeTo: sidebar.view)
        }

        cancelSidebarPresentationAnimation()
        if visible {
            onSidebarHidden = nil
            isSimulatorSidebarVisible = true
            syncSidebarTargetWidths()
            if animated {
                animateSidebarPresentation(to: 1, response: 0.38, dampingRatio: 0.78, duration: 0.52)
            } else {
                sidebarPresentation = 1
                layoutContent()
            }
        } else {
            cancelSidebarWidthAnimation()
            isSimulatorSidebarVisible = false
            onSidebarHidden = onHidden
            if animated, sidebarPresentation > 0.01 {
                animateSidebarPresentation(to: 0, response: 0.24, dampingRatio: 0.94, duration: 0.28)
            } else {
                sidebarPresentation = 0
                layoutContent()
                let callback = onSidebarHidden
                onSidebarHidden = nil
                callback?()
            }
        }
    }

    func setSimulatorSidebarLandscape(_ isLandscape: Bool, animated: Bool) {
        isLandscapeSidebar = isLandscape
        let target = isLandscape ? landscapeSidebarWidth : portraitSidebarWidth
        syncSidebarTargetWidths()
        animateSidebarWidth(to: target, animated: animated && isSimulatorSidebarVisible)
    }

    private func cancelSidebarWidthAnimation() {
        sidebarWidthTimer?.invalidate()
        sidebarWidthTimer = nil
    }

    private func cancelSidebarPresentationAnimation() {
        sidebarPresentationTimer?.invalidate()
        sidebarPresentationTimer = nil
    }

    /// Evaluates a damped harmonic spring from `0` to `1` at elapsed time `t`.
    /// For `dampingRatio < 1`, produces a lively elastic overshoot.
    private static func springProgress(elapsed: TimeInterval, response: TimeInterval, dampingRatio: Double) -> Double {
        guard elapsed > 0 else { return 0 }
        let omega = (2.0 * .pi) / max(0.05, response)
        let zeta = min(max(dampingRatio, 0.2), 1.0)
        let decay = exp(-zeta * omega * elapsed)
        if zeta < 0.999 {
            let root = sqrt(1.0 - zeta * zeta)
            let omegaD = omega * root
            return 1.0 - decay * (cos(omegaD * elapsed) + (zeta / root) * sin(omegaD * elapsed))
        } else {
            return 1.0 - decay * (1.0 + omega * elapsed)
        }
    }

    private func animateSidebarPresentation(
        to target: CGFloat,
        response: TimeInterval,
        dampingRatio: Double,
        duration: TimeInterval
    ) {
        let start = sidebarPresentation
        let startTime = CACurrentMediaTime()
        layoutContent()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let elapsed = CACurrentMediaTime() - startTime
                if elapsed >= duration {
                    self.sidebarPresentation = target
                    self.cancelSidebarPresentationAnimation()
                    self.layoutContent()
                    if target == 0 {
                        let callback = self.onSidebarHidden
                        self.onSidebarHidden = nil
                        callback?()
                    }
                    return
                }
                let progress = Self.springProgress(
                    elapsed: elapsed,
                    response: response,
                    dampingRatio: dampingRatio)
                self.sidebarPresentation = start + (target - start) * CGFloat(progress)
                self.layoutContent()
            }
        }
        sidebarPresentationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func animateSidebarWidth(to target: CGFloat, animated: Bool) {
        cancelSidebarWidthAnimation()
        let end = clampedSidebarWidth(target)
        guard animated, abs(end - currentSidebarWidth) > 0.5 else {
            currentSidebarWidth = end
            layoutContent()
            return
        }
        let start = currentSidebarWidth
        let duration: TimeInterval = 0.48
        let startTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let elapsed = CACurrentMediaTime() - startTime
                if elapsed >= duration {
                    self.currentSidebarWidth = end
                    self.cancelSidebarWidthAnimation()
                    self.layoutContent()
                    return
                }
                let progress = Self.springProgress(
                    elapsed: elapsed,
                    response: 0.42,
                    dampingRatio: 0.84)
                self.currentSidebarWidth = self.clampedSidebarWidth(start + (end - start) * CGFloat(progress))
                self.layoutContent()
            }
        }
        sidebarWidthTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Interactive resize handle residing in the `8pt` gutter between the
    /// terminal split and the simulator sidebar.
    private final class SidebarResizeDividerView: NSView {
        var currentWidth: (() -> CGFloat)?
        var onDrag: ((CGFloat) -> Void)?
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
                needsDisplay = true
            }
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let deltaX = startMouseX - next.locationInWindow.x
                onDrag?(startWidth + deltaX)
                if next.type == .leftMouseUp { break }
            }
        }
    }

    func add(_ split: SplitViewController, hidden: Bool) {
        addChild(split)
        let content = split.view
        content.isHidden = hidden
        content.frame = tabBounds
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
    }

    /// `split` leaves this window, or closes. A hold or a fade under way was
    /// this window's: it must not reach the view once another window has it.
    func remove(_ split: SplitViewController) {
        if held === split { held = nil }
        if shown === split { shown = nil }
        cancelFade(split.view)
        contentView?.inert.remove(split.view)
        split.view.layer?.removeAllAnimations()
        split.view.alphaValue = 1
        split.view.removeFromSuperview()
        split.removeFromParent()
    }

    private var contentView: WindowContentView? { viewIfLoaded as? WindowContentView }

    private func setHidden(_ hidden: Bool, _ split: SplitViewController) {
        if hidden {
            cancelFade(split.view)
            contentView?.inert.remove(split.view)
        }
        guard split.view.isHidden != hidden else { return }
        split.view.isHidden = hidden
        // A tab going behind has no window event to say so; its reader's
        // priority follows here. One coming forward gets it from its redraw.
        if hidden { for pane in split.panes { pane.updateReaderPriority() } }
    }

    private weak var shown: SplitViewController?
    private var revealsAfterClose = false
    /// Which way the canvas moves: 1 toward a tab further along the row,
    /// the new one coming in from the right; -1 back toward the start, the
    /// way a closing tab hands over, so a close reads as an open undone.
    private var direction: CGFloat = 1
    private var fadeGenerations: [ObjectIdentifier: UUID] = [:]
    /// The tab that stays drawn over a new one until the new one has drawn
    /// its shell's first output.
    private weak var held: SplitViewController?

    /// Shows `split`. With `previous`, that tab stays on top until
    /// `releaseHeld()` or a short timeout, so a new tab never flashes an
    /// empty canvas before its prompt arrives. `split` draws beneath it
    /// meanwhile and already has the keyboard.
    func show(_ split: SplitViewController, holding previous: SplitViewController? = nil,
              direction: CGFloat = 1) {
        releaseHeld(animated: false)
        if !revealsAfterClose { self.direction = direction }
        shown = split
        let holding = previous.flatMap { $0 !== split && $0.parent === self ? $0 : nil }
        for case let child as SplitViewController in children {
            setHidden(child !== split && child !== holding, child)
        }
        contentView?.inert.remove(split.view)
        split.view.frame = tabBounds
        split.view.layer?.removeAnimation(forKey: "corta.tab.content.enter")
        cancelFade(split.view)
        if revealsAfterClose {
            revealsAfterClose = false
            Self.reveal(split.view, from: self.direction)
        }
        guard let holding else { return }
        held = holding
        // Still drawn, but no longer the tab: a click belongs to the one
        // that already has the keyboard.
        contentView?.inert.add(holding.view)
        view.addSubview(split.view, positioned: .below, relativeTo: holding.view)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdLimit) { [weak self, weak holding] in
            guard let self, let holding, self.held === holding else { return }
            self.releaseHeld()
        }
    }

    /// Long enough for a usual shell start, short enough not to feel slow.
    static let holdLimit: TimeInterval = 0.3

    /// Releases the hold only if `split` is the tab held, so a new tab's
    /// first output cannot lift a later hold over another new tab.
    func releaseHeld(ifHolding split: SplitViewController?) {
        guard let split, held === split else { return }
        releaseHeld()
    }

    /// The held tab fades away, unless it has been shown again since: the
    /// switch is seen, as a short cross-fade rather than an empty frame.
    func releaseHeld(animated: Bool = true) {
        guard let held else { return }
        self.held = nil
        guard held !== shown else {
            contentView?.inert.remove(held.view)
            return
        }
        guard animated, view.window?.isVisible == true else {
            setHidden(true, held)
            contentView?.inert.remove(held.view)
            return
        }
        if let shown { Self.reveal(shown.view, from: direction) }
        fadeOut(held.view) { [weak self, weak held] in
            // Only while it is still this window's: a tab moved away during
            // the fade is another window's to show or hide.
            guard let self, let held, held.parent === self else { return }
            self.contentView?.inert.remove(held.view)
            self.setHidden(held !== self.shown, held)
        }
    }

    /// A closing tab that was in front: it leaves the container now, but its
    /// last frame stays on top until the tab behind it has drawn, then fades.
    /// Hidden tabs do not draw, so showing one at once flashed an empty canvas.
    func retire(_ split: SplitViewController) {
        let content = split.view
        split.removeFromParent()
        guard view.window?.isVisible == true, content.superview === view else {
            content.removeFromSuperview()
            return
        }
        revealsAfterClose = true
        direction = -1
        content.isHidden = false
        view.addSubview(content, positioned: .above, relativeTo: nil)
        contentView?.inert.add(content)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstFrameDelay) {
            self.fadeOut(content) { content.removeFromSuperview() }
        }
    }

    /// About two frames: the newly shown tab's first one is presented.
    static let firstFrameDelay: TimeInterval = 0.034
    static let fadeDuration: TimeInterval = 0.24

    /// Move the whole composited terminal surface, including its Metal text,
    /// without resizing the grid or scaling glyphs. Run after the first-frame
    /// hold, so shell startup cannot consume the visible transition.
    private static func reveal(_ content: NSView, from direction: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        content.wantsLayer = true
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 18 * direction
        slide.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.7
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = fadeDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        content.layer?.add(group, forKey: "corta.tab.content.enter")
    }

    private func cancelFade(_ content: NSView) {
        fadeGenerations.removeValue(forKey: ObjectIdentifier(content))
        content.layer?.removeAnimation(forKey: "corta.tab.content.leave")
    }

    private func fadeOut(_ content: NSView, completion: @escaping @MainActor () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            completion()
            return
        }
        content.wantsLayer = true
        guard let layer = content.layer else { completion(); return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 0
        slide.toValue = -18 * direction
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = Self.fadeDuration
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        let id = ObjectIdentifier(content)
        let generation = UUID()
        fadeGenerations[id] = generation
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.fadeGenerations[id] == generation else { return }
                self.fadeGenerations.removeValue(forKey: id)
                completion()
                layer.removeAnimation(forKey: "corta.tab.content.leave")
            }
        }
        layer.add(group, forKey: "corta.tab.content.leave")
        CATransaction.commit()
    }
}

extension NSWindow {
    /// The split view a window shows: its selected tab's, or the content of
    /// a window that is not a tabbed one (tests host splits that way).
    var terminalSplit: SplitViewController? {
        if let controller = windowController as? TerminalWindowController {
            return controller.selectedTab?.split
        }
        return contentViewController as? SplitViewController
    }

    /// Every tab's split view in this window, in tab order.
    var terminalSplits: [SplitViewController] {
        if let controller = windowController as? TerminalWindowController {
            return controller.tabs.map(\.split)
        }
        return (contentViewController as? SplitViewController).map { [$0] } ?? []
    }
}
