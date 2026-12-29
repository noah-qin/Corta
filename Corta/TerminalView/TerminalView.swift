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
import Metal
import QuartzCore

/// An `NSView` hosting a `CAMetalLayer`. This file owns the layer and the
/// drawable size; `FrameScheduler` owns the display link, and input lives
/// in the `TerminalView+Keyboard/IME/Mouse/Scroll` extensions.
final class TerminalView: NSView, CALayerDelegate {
    private let metalLayer = CAMetalLayer()
    private lazy var frameScheduler = FrameScheduler(metalLayer: metalLayer)
    /// Recreated with `frameScheduler` on each `viewDidMoveToWindow`: it
    /// observes one window's key state, so a stale instance would stop
    /// tracking focus after a tab moves windows. Not `private` because
    /// `TerminalView+Scroll.swift` reports gesture phases to it.
    var renderPolicy: RenderPolicy?
    /// Pauses rendering while the window is occluded; replaced when changing windows.
    private var inputGeometryObservers: [NSObjectProtocol] = []
    private var occlusionObserver: NSObjectProtocol?
    /// Mouse-moved tracking for ⌘-hover link feedback; `.inVisibleRect`
    /// keeps it glued to the visible area across resizes.
    private var mouseTrackingArea: NSTrackingArea?
    weak var activeCopyMode: PaneKeyboardCopy? {
        didSet {
            pendingSequence = .init()
            resetDeliveredKeys()
        }
    }
    /// The toast (`showToast`) and its dismissal; stored so a second toast
    /// replaces the first rather than stacking.
    var toastLayer: CALayer?
    var toastDismissal: DispatchWorkItem?

    // Accessibility (`TerminalView+Accessibility.swift`); extensions cannot
    // add storage.

    /// Text, cursor and selection, flattened; installed by `TerminalPaneViewController` so
    /// the view needs no knowledge of `Grid`.
    var accessibilitySnapshotProvider: (() -> TerminalAccessibilitySnapshot?)?
    /// One cell's rect in view coordinates, for VoiceOver's cursor.
    var accessibilityCellFrameProvider: ((_ row: Int, _ column: Int) -> CGRect)?
    /// Applies a selection an assistive client set through
    /// `setAccessibilitySelectedTextRange(_:)`; `nil` clears it. The view maps
    /// the client's UTF-16 range through the snapshot, but the selection lives
    /// in the core (D06), so the pane records it.
    var onAccessibilitySetSelection: ((TerminalSelection?) -> Void)?
    var cachedAccessibilitySnapshot: TerminalAccessibilitySnapshot?
    var cachedAccessibilitySnapshotTime: CFTimeInterval = 0
    var lastAccessibilityPost: CFTimeInterval = 0
    /// The trailing `valueChanged` post owed inside the rate-limit interval.
    var pendingAccessibilityPost: DispatchWorkItem?
    /// How a change notification reaches AppKit. `nil` posts through
    /// `NSAccessibility`; a test records the post instead, since the test
    /// host cannot attach a real AX client to itself.
    var accessibilityNotificationPoster: ((TerminalView, NSAccessibility.Notification) -> Void)?

    /// Called once per accepted frame on the main thread; forwarded to
    /// `frameScheduler`.
    var onRenderFrame: ((CGSize, CAMetalDrawable) -> Bool)? {
        get { frameScheduler.onRenderFrame }
        set { frameScheduler.onRenderFrame = newValue }
    }

    /// Does the per-frame prepare/diff work and reports whether anything is
    /// still pending; `false` lets the scheduler pause, keeping idle CPU near
    /// zero (`PERFORMANCE.md` §3). Forwarded to `frameScheduler`.
    var shouldRenderFrame: (() -> Bool)? {
        get { frameScheduler.shouldRenderFrame }
        set { frameScheduler.shouldRenderFrame = newValue }
    }

    func refreshFrameDriver() {
        frameScheduler.isHidden = { [weak self] in self?.isHiddenOrHasHiddenAncestor ?? true }
        frameScheduler.attach(to: window)
    }

    /// Primary delivery callback returning whether the active session accepted the bytes.
    var onKeyWrite: (([UInt8]) -> Bool)?
    /// Identifies the session receiving key events so releases never cross sessions.
    var keySessionID: (() -> UUID?)?
    /// The key event the input context is handling right now.
    var keyEventInInputContext: NSEvent?
    /// Kitty-releasable presses whose bytes were actually accepted by the active session.
    var deliveredKeyPresses: [UInt16: DeliveredKeyPress] = [:]
    var focusObservers: [NSObjectProtocol] = []

    var onScroll: ((ScrollGesture) -> Void)?

    /// A paste request; reading, sanitising and warning is the controller's
    /// job (`SECURITY.md` §2.3).
    var onPaste: (() -> Void)?

    /// ⌃Tab / ⇧⌃Tab: the next or previous tab, as every Mac tabbed window
    /// moves. True when a window took it; false sends the key on as bytes.
    var onCycleTab: ((Int) -> Bool)?

    /// Search shortcuts, offered first in `keyDown`: while the bar is open Esc
    /// must dismiss it rather than reach the child. Returns whether the event
    /// was handled. ⌘G / ⇧⌘G are fixed menu items with no `bind.` key.
    var onSearchKey: ((NSEvent) -> Bool)?
    var onCompletionKey: ((NSEvent) -> Bool)?
    var onEndedSessionKey: ((NSEvent) -> Bool)?
    let shellOverlay = ShellOverlayView()
    var onInputContextChange: (() -> Void)?
    var inputCompositionRect: CGRect?
    var lastInputCompositionScreenRect: CGRect?

    /// A live resize ended; deliver the final size without the debounce.
    var onLiveResizeEnded: (() -> Void)?

    /// The view became first responder, by any route; the split controller
    /// tracks the focused pane from this.
    var onFocus: (() -> Void)?

    // Mode and config closures below are read per key event: a program or a
    // config edit can change them at any point, and the next keystroke must
    // honour it.

    /// LNM (`CSI 20 h`): Return sends CR LF.
    var isNewLineMode: (() -> Bool)?

    var keyboardEnhancements: (() -> KeyboardEnhancementFlags)?

    /// DECCKM (`CSI ? 1 h`): cursor keys send SS3 forms.
    var applicationCursorKeys: (() -> Bool)?

    /// DECKPAM (`ESC =`): the keypad sends SS3 forms.
    var applicationKeypad: (() -> Bool)?

    /// ⌥ as Meta (ESC prefix) rather than composing.
    var optionAsMeta: (() -> Bool)?
    var optionBehavior: ((NSEvent.ModifierFlags) -> Bool)?
    var pendingSequence = ShortcutSequence.State()

    /// The shortcut table in force. Keys `keyDown` handles itself (paste,
    /// scrollback jumps) match against it, never a literal.
    var keybindings: (() -> Keybindings)?
    var isPrivateSession = false

    /// Starts an asynchronous drop bound to the pane's current input target.
    var onFileDrop: ((NSPasteboard) -> Bool)?
    /// The word under a force touch and the popover anchor.
    var onLookUp: ((CGPoint) -> (String, CGPoint)?)?
    /// The selection as text for the Services menu.
    var onServicesSelection: (() -> String?)?
    var canProvideServicesSelection: (() -> Bool)?
    /// Text a service returned, sent like a sanitised paste.
    var onServicesInsert: ((String) -> Void)?

    /// Pinch deltas; the controller spends them in whole font-size steps.
    var onMagnify: ((CGFloat) -> Void)?
    /// The pinch ended; the unspent remainder is dropped.
    var onMagnifyEnded: (() -> Void)?

    /// The backing scale changed; the glyph atlas must be re-rasterised.
    var onBackingScaleChange: ((CGFloat) -> Void)?

    /// The drawable resized; the damage diff can't see that (the grid is
    /// unchanged), so the frame is forced from here.
    var onDrawableSizeChange: (() -> Void)?

    /// The pane's controller, via the responder chain — with splits it is not
    /// the window's `contentViewController`.
    var paneController: TerminalPaneViewController? {
        sequence(first: self as NSResponder, next: { $0.nextResponder })
            .first { $0 is TerminalPaneViewController } as? TerminalPaneViewController
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus?(); onInputContextChange?() }
        return accepted
    }

    // Storage for `TerminalView+Mouse.swift` and `TerminalView+Scroll.swift`.

    /// Whether the child asked for mouse reports; when off, the mouse scrolls
    /// the scrollback.
    var isMouseReportingEnabled: (() -> Bool)?
    var mouseTrackingMode: (() -> MouseTrackingMode)?
    var mouseOverrideModifier: Configuration.MouseOverrideModifier = .option
    var reportedMouseButtons: Set<Int> = []
    var lastMouseReportCell: (column: Int, row: Int)?
    var didShowMouseOverrideHint = false

    var onMouseBytes: (([UInt8]) -> Void)?

    /// From the renderer's metrics.
    var cellSize: CGSize = .zero

    /// The cursor cell's rect in view coordinates, for the IME candidate
    /// window and preedit overlay; nil when not visible.
    var cursorRectProvider: (() -> CGRect?)?

    /// The preedit font, tracking the renderer's font and ⌘= size.
    var preeditFontProvider: (() -> NSFont)?

    /// Point to cell for SGR mouse reports. The shell owns the insets and the
    /// bottom-anchored origin; a raw divide is off by about a column and two
    /// rows.
    var cellAtPoint: ((CGPoint) -> (column: Int, row: Int))?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        // Order matters, silently: assigning `layer` before `wantsLayer` makes a
        // layer-hosting view. The reverse makes it layer-backed, and the
        // CAMetalLayer never joins the compositing tree.
        layer = metalLayer
        wantsLayer = true
        metalLayer.delegate = self
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = QuadPipelineCache.pixelFormat
        // Tag the drawable sRGB; untagged it is read as Display P3 and every
        // colour renders oversaturated. `.bgra8Unorm`, not `_srgb`: the values
        // are already sRGB-encoded (see `QuadPipelineCache`).
        // macOS 26's compatibility present copies into this drawable.
        metalLayer.framebufferOnly = !DirectFullScreen.presentsByCopy([])
        // Double buffering, opt-in for measurement. Two drawables can save a
        // frame of latency or add it (`nextDrawable` blocks more), depending on
        // the machine; the default 3 is what was measured (`PERFORMANCE.md`
        // §5.7). This lets the A/B be two launches of one binary, traced with
        // `InputLatencySignposts`. An environment variable, not a config key:
        // nobody should tune it (D10).
        if let count = DiagnosticsEnvironment.maxDrawables() {
            metalLayer.maximumDrawableCount = count
        }
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Opaque, like the window: the canvas is content, not glass, and the
        // compositor need not blend it. Until a frame lands, and around a
        // resize, the layer's own colour shows — the theme's, never what is
        // behind the window.
        metalLayer.isOpaque = true
        applyCanvasBackground()
        // A hosted layer isn't clipped by the window's rounded corners. The view
        // is flipped, so MinY corners are the top ones; `layout()` rounds only the
        // corners this pane touches, or an interior pane notches the divider.
        metalLayer.cornerRadius = 10
        metalLayer.maskedCorners = []
        metalLayer.masksToBounds = true
        // No implicit geometry animations: on a zoom or fullscreen transition
        // Core Animation would scale the previous frame with the bounds, and the
        // text visibly grows then snaps back. What the layer shows until the
        // next frame is `layerContentsPlacement`'s job, below.
        metalLayer.actions = [
            "bounds": NSNull(), "position": NSNull(), "contents": NSNull(),
            "contentsScale": NSNull(), "cornerRadius": NSNull(),
        ]
        // Through AppKit, not the layer: AppKit owns `contentsGravity` for a
        // layer-hosting view and overwrites it (measured). The default
        // `.scaleAxesIndependently` stretched the last frame during a zoom;
        // `.topLeft` holds it at true size.
        layerContentsPlacement = .topLeft
        // The drawable is the content; the view never redraws itself.
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        registerForFileDrags()
    }

    /// Tears the display link down for a pane that is closing. A closed
    /// window keeps its views, so `viewDidMoveToWindow` never sees `nil`:
    /// without this the link stays on the main run loop, and the run loop
    /// keeps the layer, this view and the whole pane alive.
    var isRendering: Bool { frameScheduler.isAttached }
    /// No tick is coming until something asks for one.
    var isFrameLinkPaused: Bool { frameScheduler.isPaused }

    /// Parks the link the moment this view or an ancestor is hidden (a
    /// background tab, D30), instead of at its next tick: the `ondemand`
    /// pacing link belongs to the window's content view, and when that view
    /// is the one hidden its ticks stop, so the tick that would park it never
    /// comes. Whatever is owed stays owed; showing the view asks for a frame.
    override func viewDidHide() {
        super.viewDidHide()
        resetDeliveredKeys()
        frameScheduler.isPaused = true
    }

    func stopRendering() {
        removeFocusObservers()
        for observer in inputGeometryObservers { NotificationCenter.default.removeObserver(observer) }
        inputGeometryObservers.removeAll()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        renderPolicy = nil
        frameScheduler.attach(to: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resetDeliveredKeys()
        removeFocusObservers()
        for observer in inputGeometryObservers { NotificationCenter.default.removeObserver(observer) }
        inputGeometryObservers.removeAll()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        refreshFrameDriver()
        renderPolicy = nil
        guard let window else { return }
        installFocusObservers(for: window)
        updateDrawableSize()
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification] {
            inputGeometryObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshInputCompositionGeometry() }
                })
        }
        refreshInputCompositionGeometry()
        renderPolicy = RenderPolicy(scheduler: frameScheduler, window: window)
        // Pause rendering while occluded. The PTY reader keeps draining
        // (`PERFORMANCE.md` §2.1), so a hidden pane's output waits, not lost.
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOcclusionState() }
        }
        updateOcclusionState()
    }

    private func updateOcclusionState() {
        paneController?.updateReaderPriority()
        guard let window else { return }
        if window.occlusionState.contains(.visible) {
            frameScheduler.isPaused = false
        } else {
            frameScheduler.isPaused = true
        }
    }

    isolated deinit {
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
        updateExteriorCornerMask()
        positionToast()
        refreshInputCompositionGeometry()
    }

    /// A pinch arrives as deltas, then a phase end; without the end, the next
    /// pinch inherits this one's remainder and jumps.
    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
        if event.phase == .ended || event.phase == .cancelled { onMagnifyEnded?() }
    }

    /// A display with another backing scale needs the glyph atlas
    /// re-rasterised, or the text goes soft.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        if let window { onBackingScaleChange?(window.backingScaleFactor) }
    }

    /// What direct presentation changes for this pane, set by
    /// `SplitViewController`: empty unless the window is full screen with
    /// one pane (`DirectFullScreen`).
    var directPresentation: DirectFullScreen = [] {
        didSet {
            guard directPresentation != oldValue else { return }
            // A copy into the drawable needs a texture that is not framebuffer-only.
            metalLayer.framebufferOnly = !DirectFullScreen.presentsByCopy(directPresentation)
            applyDirectColorSpace()
            updateExteriorCornerMask()
        }
    }

    /// Experimental only: the screen's own colour space. Colours are not
    /// converted to match, so they render off.
    func applyDirectColorSpace() {
        let screenSpace = directPresentation.contains(.colorspace)
            ? window?.screen?.colorSpace?.cgColorSpace : nil
        metalLayer.colorspace = screenSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
    }

    /// Rounds only the window top corners this pane touches (see
    /// `commonInit`).
    private func updateExteriorCornerMask() {
        // A masked layer is composited; full screen has no corners to round.
        let masks = !directPresentation.contains(.mask)
        if metalLayer.masksToBounds != masks {
            metalLayer.masksToBounds = masks
            metalLayer.cornerRadius = masks ? 10 : 0
        }
        guard masks, let window else {
            metalLayer.maskedCorners = []
            return
        }
        // Window coordinates are y-up and the content spans the frame.
        let edges = TerminalLayout.exteriorEdges(
            paneFrameInWindow: convert(bounds, to: nil), windowSize: window.frame.size)
        var mask: CACornerMask = []
        // The hosted layer is flipped: MinY is the top.
        if edges.top && edges.left { mask.insert(.layerMinXMinYCorner) }
        if edges.top && edges.right { mask.insert(.layerMaxXMinYCorner) }
        metalLayer.maskedCorners = mask
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onLiveResizeEnded?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let mouseTrackingArea { removeTrackingArea(mouseTrackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        mouseTrackingArea = area
    }
}

// MARK: - Frames, canvas and bell

extension TerminalView {
    /// Wakes the parked scheduler; main thread only.
    func setNeedsRedraw() {
        frameScheduler.resume()
    }

    func renderEchoOnDemand() -> Bool { frameScheduler.renderEchoOnDemand() }

    /// Shared input hook, independent of diagnostic sampling.
    func noteUserInput() {
        paneController?.updateReaderPriority(input: true)
        frameScheduler.noteInput()
        renderPolicy?.noteInput()
    }

    /// Starts a keypress-to-glass sample (`RenderMetrics`); a frame that
    /// never reached the glass wakes this pane for another.
    func noteKeystrokeForMetrics(at timestamp: TimeInterval) {
        guard RenderMetrics.isEnabled else { return }
        RenderMetrics.noteKeystroke(at: timestamp) { [weak self] in
            DispatchQueue.main.async { self?.setNeedsRedraw() }
        }
    }

    /// Sizes the drawable for the current bounds and asks for a frame.
    /// Returns immediately; the frame lands on the next vsync.
    func drawNow() {
        updateDrawableSize()
        frameScheduler.resume()
    }

    /// The theme's background on the layer itself, shown before the first
    /// frame and wherever the drawable has not caught up. On setup and on
    /// every theme or appearance change.
    func applyCanvasBackground() {
        let canvasColor = TerminalColorPalette.defaultBackground
        metalLayer.backgroundColor = CGColor(
            srgbRed: CGFloat(canvasColor.x), green: CGFloat(canvasColor.y), blue: CGFloat(canvasColor.z), alpha: 1)
    }

    /// The visual bell, drawn on the layer.
    func flashBell() {
        // Reduce Motion means no movement, not no signal: hold the flash steady
        // for the same span instead of fading.
        if SystemAccessibility.reduceMotion {
            flashBellWithoutMotion()
            return
        }
        let flash = CALayer()
        flash.frame = bounds
        flash.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        flash.cornerRadius = metalLayer.cornerRadius
        flash.maskedCorners = metalLayer.maskedCorners
        layer?.addSublayer(flash)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { flash.removeFromSuperlayer() }
        flash.add(fade, forKey: "flash")
        CATransaction.commit()
    }

    private func flashBellWithoutMotion() {
        let flash = CALayer()
        flash.frame = bounds
        flash.backgroundColor = NSColor.white.withAlphaComponent(0.35).cgColor
        flash.cornerRadius = metalLayer.cornerRadius
        flash.maskedCorners = metalLayer.maskedCorners
        layer?.addSublayer(flash)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            flash.removeFromSuperlayer()
        }
    }
}

// MARK: - Drawable size

extension TerminalView {
    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 1
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        // AppKit can collapse a split to zero during a pane move. Keep the
        // last usable drawable until Metal can allocate at least one pixel.
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return }
        guard metalLayer.contentsScale != scale || metalLayer.drawableSize != size else { return }
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = size
        // A resized drawable holds a stale frame, and the unchanged grid gives
        // the damage diff nothing to report; ask for a frame.
        onDrawableSizeChange?()
    }

}

/// One scroll input for the scrollback viewport; the controller clamps
/// `.lines` and sizes `.page`.
enum ScrollGesture {
    /// A relative line delta; positive scrolls back into history.
    case lines(Int)
    case page(up: Bool)
    case toTop
    case toBottom
}
