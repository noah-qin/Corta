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

/// What a pane's focus indicators need from the pane.
protocol PaneFocusHost: AnyObject {
    var view: NSView { get }
    var session: TerminalSession! { get }
    var splitController: SplitViewController? { get }
    var isFocusedPane: Bool { get }
    /// The focused pane of the tab in front (D30): tabs share a window, so
    /// every tab has a focused pane, but only one holds the keyboard.
    var holdsWindowFocus: Bool { get }
    var scrollOffset: Int { get }
    var didTeardown: Bool { get }
    var inputSourceIndicator: PaneInputSourceIndicator { get }
    /// How far the window's chrome reaches over the pane's top edge.
    var chromeOverlap: CGFloat { get }
    func invalidateDisplay()
}

/// How a pane shows, and reports, that it has the keyboard: the dim over an
/// unfocused split pane, the ring and highlight on the focused one, the
/// blinking cursor only the focused pane draws, and focus reporting
/// (`?1004`): `CSI I` / `CSI O`, which Neovim's `autoread` and tmux's
/// `focus-events` rely on. Focused means this pane holds the keyboard and
/// its window is key.
final class PaneFocus: NSObject {
    weak var host: PaneFocusHost?

    /// Dims unfocused panes; never intercepts input (`PassthroughView`).
    private(set) var dimView: NSView?
    /// On `hasUserFocus`, not `isFocusedPane`: hidden when the window resigns
    /// key, like the ring — neither claims where the keyboard *would* go.
    private(set) var highlightView: NSView?
    /// The positive focus signal, so unfocused panes need not look disabled.
    private(set) var ringView: NSView?
    /// Re-tensioned every layout, so a top pane's ring clears a tab bar that
    /// appears, hides or is dragged out.
    private var ringTopConstraint: NSLayoutConstraint?
    /// `nil` until the first `?1004` report, so it always goes out.
    private(set) var lastReportedFocus: Bool?
    private var isObservingWindows = false

    private let handoff = CursorHandoffMailbox()
    var handoffSignal: CursorHandoffMailbox { handoff }
    private var lastCursorOutputRevision: UInt64 = 0
    private var idleCursorLayer: CursorLayerPresentation?
    private var pendingCursorLayer: CursorLayerPresentation?
    /// Of the last frame's grid, only what the idle cursor layer needs: a
    /// whole `Grid` kept between frames held its history and images alive
    /// past the diff (`PERFORMANCE.md` §5.9). A capture takes a fresh
    /// snapshot and drops it at once.
    private var lastCursorRows = 0
    private var lastCursorHasImages = false
    private var blinkIsInvalidating = false
    private var cursorOffAt: CFTimeInterval?

    /// Retire the independent CA cursor before submitting a replacement Metal
    /// frame. Its graph removal still waits for a positive presented callback.
    func noteCursorActivity() {
        guard !blinkIsInvalidating else { return }
        cancelCursorCapture()
        handoff.takeBack()
        pendingCursorLayer = nil
        cursorBlinkVisible = true
        cursorBlinkTimer?.invalidate()
        cursorBlinkTimer = nil
    }
    func framePresented(token: UInt64) {
        let previous = handoff.phase
        guard handoff.presented(token) else { return }
        if previous == .awaitingLayer {
            guard canBlinkCursor, let layer = pendingCursorLayer else {
                stopCursorBlink()
                return
            }
            pendingCursorLayer = nil
            idleCursorLayer = layer
            (host as? TerminalPaneViewController)?.terminalView?.layer?.addSublayer(layer.layer)
            _ = layer.startBlink(beginTime: cursorOffAt ?? CACurrentMediaTime())
        } else {
            idleCursorLayer?.layer.removeFromSuperlayer()
            idleCursorLayer = nil
        }
    }

    private var cursorCaptureTask: Task<Void, Never>?
    private var cursorCaptureGeneration: UInt64 = 0
    private var cursorCaptureRetryAfter: ContinuousClock.Instant?

    private func cancelCursorCapture() {
        cursorCaptureGeneration &+= 1
        cursorCaptureTask?.cancel()
        cursorCaptureTask = nil
    }

    private func prepareIdleCursorLayer() {
        guard cursorCaptureTask == nil,
            handoff.snapshot.outputRevision == lastCursorOutputRevision,
            cursorCaptureRetryAfter.map({ ContinuousClock.now >= $0 }) ?? true else { return }
        guard lastBlinkStyle == .blinkingBlock else {
            if let layer = makeIdleCursorLayer() { installIdleCursorLayer(layer) }
            return
        }
        // Taken now and dropped with the task: the frame's own was released
        // after its diff. Output since that frame moved the cursor or its
        // cell, and the capture waits for the next idle moment.
        guard let pane = host as? TerminalPaneViewController, let renderer = pane.terminalRenderer,
            let grid = pane.session?.snapshot(), grid.cursor == lastBlinkCursor, grid.rows == lastCursorRows,
            handoff.snapshot.outputRevision == lastCursorOutputRevision
        else { return }
        let generation = cursorCaptureGeneration
        let revision = lastCursorOutputRevision
        cursorCaptureTask = Task { [weak self] in
            let capture = await renderer.cursorImageAsync(grid: grid)
            guard let self, !Task.isCancelled, generation == self.cursorCaptureGeneration else { return }
            self.cursorCaptureTask = nil
            guard self.canBlinkCursor, self.lastBlinkStyle == .blinkingBlock,
                self.lastCursorOutputRevision == revision,
                self.handoff.snapshot.outputRevision == revision, self.handoff.phase == .metal else { return }
            guard let capture, let layer = self.makeIdleCursorLayer(capture: capture) else {
                self.cursorCaptureRetryAfter = .now.advanced(by: .seconds(5))
                return
            }
            self.cursorCaptureRetryAfter = nil
            self.installIdleCursorLayer(layer)
        }
    }

    private func installIdleCursorLayer(_ layer: CursorLayerPresentation) {
        guard handoff.handOff(expectedOutputRevision: lastCursorOutputRevision, presentation: layer) != nil
        else { return }
        pendingCursorLayer = layer
        cursorBlinkTimer?.invalidate()
        cursorBlinkTimer = nil
        blinkIsInvalidating = true
        host?.invalidateDisplay()
        blinkIsInvalidating = false
    }

    private var cursorBlinkTimer: Timer?
    /// False for the off half of a blink.
    private(set) var cursorBlinkVisible = true
    private var lastBlinkCursor: Cursor?
    private var lastBlinkStyle: CursorStyle?

    init(host: PaneFocusHost? = nil) {
        self.host = host
    }

    // MARK: - Views

    /// Adds the dim, highlight and ring over `view`'s content, replacing any
    /// from a previous setup.
    func installViews(in view: NSView) {
        removeViews()
        let dim = Self.overlay(in: view)
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.unfocusedDim).cgColor
        dimView = dim

        let highlight = Self.overlay(in: view)
        highlight.layer?.backgroundColor =
            NSColor.controlAccentColor.withAlphaComponent(Self.focusHighlightAlpha).cgColor
        highlightView = highlight

        let ring = PassthroughView()
        ring.wantsLayer = true
        ring.layer?.borderWidth = Self.focusRingWidth
        ring.layer?.cornerRadius = TerminalLayout.windowCornerRadius
        ring.layer?.cornerCurve = .continuous
        ring.layer?.borderColor = Self.focusRingColor.cgColor
        ring.isHidden = true
        ring.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ring)
        let ringTop = ring.topAnchor.constraint(
            equalTo: view.topAnchor, constant: Self.focusRingWidth / 2)
        // Pane moves briefly leave the surface at zero size. Allow the
        // inset to collapse until the destination split lays out the pane.
        let trailing = ring.trailingAnchor.constraint(
            equalTo: view.trailingAnchor, constant: -Self.focusRingWidth / 2)
        let bottom = ring.bottomAnchor.constraint(
            equalTo: view.bottomAnchor, constant: -Self.focusRingWidth / 2)
        trailing.priority = .init(999)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([
            ring.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.focusRingWidth / 2),
            trailing, ringTop, bottom,
        ])
        ringTopConstraint = ringTop
        ringView = ring
    }

    func removeViews() {
        for view in [dimView, highlightView, ringView] { view?.removeFromSuperview() }
        dimView = nil
        highlightView = nil
        ringView = nil
        ringTopConstraint = nil
    }

    /// A hidden, full-size layer-backed view that lets input through.
    private static func overlay(in view: NSView) -> NSView {
        let overlay = PassthroughView()
        overlay.wantsLayer = true
        overlay.isHidden = true
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        return overlay
    }

    /// Tab bar changes are all layout passes, so the pane's `viewDidLayout`
    /// suffices.
    func updateLayout() {
        guard let host, let ring = ringView else { return }
        ringTopConstraint?.constant = host.chromeOverlap + Self.focusRingWidth / 2
        if host.view is PaneSurfaceView {
            ring.layer?.cornerRadius = PaneSurfaceView.radius
            ring.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner,
                                        .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            return
        }
        // Only corners that are the window's, as `TerminalView` does for the
        // drawable; the pane's view is not flipped, so `MaxY` is the top.
        guard let window = host.view.window else { return }
        let edges = TerminalLayout.exteriorEdges(
            paneFrameInWindow: host.view.convert(host.view.bounds, to: nil),
            windowSize: window.frame.size)
        var mask: CACornerMask = []
        if edges.top && edges.left { mask.insert(.layerMinXMaxYCorner) }
        if edges.top && edges.right { mask.insert(.layerMaxXMaxYCorner) }
        ring.layer?.maskedCorners = mask
    }

    /// The indicators for the pane's focus now, and the report to the child.
    func applyAppearance() {
        guard let host else { return }
        let subtle = host.view is PaneSurfaceView && !SystemAccessibility.increaseContrast
        if subtle {
            // A veil in the theme's own colour softens inactive text without
            // making the entire card look disabled or tinting the active one.
            let canvas = PaneSurfaceView.canvasColor
            let light = canvas.redComponent + canvas.greenComponent + canvas.blueComponent > 1.5
            let veil = canvas.blended(withFraction: 0.05, of: light ? .black : .white) ?? canvas
            dimView?.layer?.backgroundColor = veil.withAlphaComponent(0.24).cgColor
        } else {
            dimView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(Self.unfocusedDim).cgColor
        }
        highlightView?.layer?.backgroundColor = NSColor.controlAccentColor
            .withAlphaComponent(Self.focusHighlightAlpha).cgColor
        // One pane needs neither.
        let inSplit = host.splitController?.hasMultiplePanes == true
        // The dim is structural and stays while the app is inactive; ring and
        // highlight follow `hasUserFocus`, so cmd-tab leaves no false ring.
        dimView?.isHidden = host.isFocusedPane || !inSplit
        let highlighted = hasUserFocus && inSplit
        ringView?.isHidden = !highlighted
        highlightView?.isHidden = !highlighted || subtle
        // Normal cards use a neutral keyline; Increase Contrast retains the
        // stronger system accent and highlight as an explicit focus signal.
        let canvas = PaneSurfaceView.canvasColor
        let light = canvas.redComponent + canvas.greenComponent + canvas.blueComponent > 1.5
        let neutral = (light ? NSColor.black : .white).withAlphaComponent(light ? 0.16 : 0.24)
        ringView?.layer?.borderColor = (subtle ? neutral : Self.focusRingColor).cgColor
        ringView?.layer?.borderWidth =
            SystemAccessibility.increaseContrast ? Self.focusRingWidth + 1 : Self.focusRingWidth
        reportIfNeeded()
        if !hasUserFocus {
            stopCursorBlink()
            host.inputSourceIndicator.view.isHidden = true
        } else {
            host.inputSourceIndicator.refreshSource()
        }
        host.invalidateDisplay()
    }

    /// Enough to tell panes apart, little enough to read through.
    static let unfocusedDim: CGFloat = 0.08
    /// A hairline; 2pt dominated small windows.
    static let focusRingWidth: CGFloat = 1
    /// Half-strength accent — full alpha was louder than the text it framed;
    /// full again under Increase Contrast.
    static var focusRingColor: NSColor {
        let accent = NSColor.controlAccentColor
        return SystemAccessibility.increaseContrast
            ? accent : accent.withAlphaComponent(focusRingAlpha)
    }

    static let focusRingAlpha: CGFloat = 0.5
    /// Stronger recoloured the text underneath.
    static let focusHighlightAlpha: CGFloat = 0.05

}

// MARK: - Focus reporting

extension PaneFocus {
    /// Focused means this pane holds the keyboard and its window is key.
    /// A background tab's focused pane does not: the window is the front
    /// tab's (D30).
    var hasUserFocus: Bool {
        guard let host else { return false }
        return host.holdsWindowFocus && (host.view.window?.isKeyWindow ?? false)
    }

    /// Reports only real changes; AppKit's key and responder churn would
    /// otherwise stream reports. Two fixed byte strings, no stream text
    /// (`SECURITY.md` §2.1).
    func reportIfNeeded() {
        let focused = hasUserFocus
        guard focused != lastReportedFocus else { return }
        lastReportedFocus = focused
        // A failed pane (no Metal 4, no shell) has no session to report to.
        guard let session = host?.session, session.isFocusReportingEnabled else { return }
        session.writeFocusReport(isFocused: focused)
    }

    private static let windowNotifications = [
        NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
        NSWindow.didChangeOcclusionStateNotification,
    ]

    /// Filtered to this pane's window, or every pane reports every window.
    func observeWindows() {
        guard !isObservingWindows else { return }
        isObservingWindows = true
        for name in Self.windowNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowFocusChanged(_:)), name: name, object: nil)
        }
    }

    @objc private func windowFocusChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === host?.view.window else { return }
        if !window.isKeyWindow { (host as? TerminalPaneViewController)?.terminalView?.pendingSequence = .init() }
        (host as? TerminalPaneViewController)?.updateReaderPriority()
        (host as? TerminalPaneViewController)?.windowTitle.windowVisibilityChanged()
        reportIfNeeded()
        // Cmd-Tab drops the ring even though the focused pane doesn't change.
        applyAppearance()
    }

    /// The pane closed.
    func stop() {
        stopCursorBlink()
        // By name: only what `observeWindows` registered.
        for name in Self.windowNotifications {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        isObservingWindows = false
    }

    // MARK: - Cursor blink

    /// The program's explicit shape (`DECSCUSR`) beats the configured one.
    func effectiveCursorStyle(grid: Grid) -> CursorStyle {
        if grid.cursorStyleIsExplicit { return grid.cursorStyle }
        let config = ConfigurationStore.shared.configuration
        return config.cursorShape.style(blinking: config.cursorBlink)
    }

    private var canBlinkCursor: Bool {
        guard let host else { return false }
        return !host.didTeardown && hasUserFocus && host.scrollOffset == 0
            && host.view.window?.occlusionState.contains(.visible) == true
    }

    func stopCursorBlink() {
        cancelCursorCapture()
        if handoff.phase != .metal { handoff.stop() }
        idleCursorLayer?.layer.removeFromSuperlayer()
        idleCursorLayer = nil
        pendingCursorLayer = nil
        cursorBlinkTimer?.invalidate()
        cursorBlinkTimer = nil
        cursorBlinkVisible = true
    }

    /// Per frame: a blinking style blinks while it may, and a moved cursor,
    /// a changed style or new output restarts it visible.
    func updateCursorBlink(grid: Grid, style: CursorStyle, reset: Bool, outputRevision: UInt64? = nil
    ) {
        let blinking = style == .blinkingBlock || style == .blinkingBar || style == .blinkingUnderline
        // A hidden cursor (`?25l`) has nothing to blink: no 2 Hz redraws.
        guard blinking && canBlinkCursor && grid.isCursorVisible else {
            stopCursorBlink()
            return
        }
        if reset || lastBlinkCursor != grid.cursor || lastBlinkStyle != style
            || handoff.phase == .awaitingMetal
        {
            noteCursorActivity()
        }
        lastCursorRows = grid.rows
        lastCursorHasImages = grid.imagePlacements.placementCount > 0
        lastCursorOutputRevision = outputRevision ?? handoff.snapshot.outputRevision
        lastBlinkCursor = grid.cursor
        lastBlinkStyle = style
        guard cursorBlinkTimer == nil, handoff.phase == .metal || handoff.phase == .awaitingMetal
        else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.canBlinkCursor else {
                    self.stopCursorBlink()
                    return
                }
                guard self.handoff.phase == .metal else { return }
                self.cursorBlinkVisible.toggle()
                if !self.cursorBlinkVisible { self.cursorOffAt = CACurrentMediaTime() }
                if !self.cursorBlinkVisible { self.prepareIdleCursorLayer() }
                self.blinkIsInvalidating = true
                self.host?.invalidateDisplay()
                self.blinkIsInvalidating = false
            }
        }
        timer.tolerance = 0.05
        cursorBlinkTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// Input falls through to the terminal view.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - The idle cursor layer

extension PaneFocus {
    fileprivate func makeIdleCursorLayer(capture: TerminalRenderer.CursorImage? = nil) -> CursorLayerPresentation? {
        guard let pane = host as? TerminalPaneViewController, let cursor = lastBlinkCursor,
            let renderer = pane.terminalRenderer, let view = pane.terminalView,
            !view.hasMarkedText(), pane.selection == nil,
            pane.search.highlights.isEmpty, pane.pointer.hoveredLink == nil,
            !lastCursorHasImages
        else { return nil }
        let metrics = renderer.pointMetrics
        let scale = renderer.scale
        let style = lastBlinkStyle ?? .block
        var column = cursor.column
        var columns = 1
        let layer = CALayer()
        layer.actions = ["opacity": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer.contentsScale = scale
        layer.opacity = 0
        layer.backgroundColor =
            NSColor(
                srgbRed: CGFloat(TerminalColorPalette.activeVariant.cursor.x),
                green: CGFloat(TerminalColorPalette.activeVariant.cursor.y),
                blue: CGFloat(TerminalColorPalette.activeVariant.cursor.z), alpha: 1
            ).cgColor
        if style == .blinkingBlock {
            guard let capture else { return nil }
            column = capture.column
            columns = capture.columns
            layer.contents = capture.image
        }
        let content = PaneFrameLoop.contentRect(
            in: view.bounds.size, scale: 1,
            gridHeight: CGFloat(lastCursorRows) * metrics.cellHeight, topInset: pane.topInset)
        var frame = CGRect(
            x: content.minX + CGFloat(column) * metrics.cellWidth,
            y: content.minY + CGFloat(cursor.row) * metrics.cellHeight,
            width: metrics.cellWidth * CGFloat(columns), height: metrics.cellHeight)
        let stroke = max(2, floor(metrics.cellHeight * scale / 8)) / scale
        if style == .blinkingBar { frame.size.width = stroke }
        if style == .blinkingUnderline {
            frame.origin.y += frame.height - stroke
            frame.size.height = stroke
        }
        layer.frame = frame
        return CursorLayerPresentation(layer: layer)
    }
}
