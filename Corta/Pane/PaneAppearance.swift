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

/// What following the configuration and appearance needs from the pane.
protocol PaneAppearanceHost: AnyObject {
    var view: NSView { get }
    var session: TerminalSession! { get }
    var terminalView: TerminalView! { get }
    var terminalRenderer: TerminalRenderer! { get }
    var splitController: SplitViewController? { get }
    var didSizeWindow: Bool { get }
    /// A change rebuilds the atlas, rasterised for one size.
    var fontSize: CGFloat { get set }
    /// Family, weight and drawing options; the size is `fontSize`.
    var fontStyle: FontStyle { get set }
    /// A temporary zoom, which a configuration change leaves alone.
    var isFontSizeZoomed: Bool { get }
    func resizeSessionToFitView(coalesce: Bool)
    /// The focus ring's width and colour follow Increase Contrast and the
    /// accent, which an appearance change can move.
    func refreshFocusAppearance()
    func invalidateDisplay()
}

/// Following the config file while running, and re-pointing the renderer
/// when the font size or backing scale changes. Each pane pulls, reading the store
/// at load and on change, so no registry is needed. Two notifications:
/// `ConfigurationStore.didChange` (the file changed) and
/// `AppearanceController.didChange` (the live variant changed, e.g. Dark
/// Mode, with no file change).
final class PaneAppearance: NSObject {
    weak var host: PaneAppearanceHost?
    private var isObserving = false
    private var fontSetObserver: NSObjectProtocol?
    /// What `observe` registers and `stop` removes, by name, so nothing else
    /// registered on this object is dropped with them.
    private static let observedNotifications: [(Notification.Name, Selector)] = [
        (ConfigurationStore.didChange, #selector(configurationChanged)),
        (AppearanceController.didChange, #selector(appearanceChanged)),
        (AppearanceController.paletteDidStep, #selector(paletteStepped)),
    ]

    init(host: PaneAppearanceHost? = nil) {
        self.host = host
    }

    // The pane's state, read and written where the code that uses it reads
    // it best.
    private var session: TerminalSession? { host?.session ?? nil }
    private var terminalView: TerminalView? { host?.terminalView ?? nil }
    private var terminalRenderer: TerminalRenderer? { host?.terminalRenderer ?? nil }
    private var fontSize: CGFloat {
        get { host?.fontSize ?? TerminalPaneViewController.defaultFontSize }
        set { host?.fontSize = newValue }
    }
    private var fontStyle: FontStyle {
        get { host?.fontStyle ?? FontStyle() }
        set { host?.fontStyle = newValue }
    }
    private var isFontSizeZoomed: Bool { host?.isFontSizeZoomed ?? false }
    private func invalidateDisplay() { host?.invalidateDisplay() }

    func observe() {
        guard !isObserving else { return }
        isObserving = true
        for (name, selector) in Self.observedNotifications {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
        }
        // Not a selector: AppKit does not say which thread posts it.
        fontSetObserver = NotificationCenter.default.addObserver(
            forName: NSFont.fontSetChangedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.fontsChanged() }
        }
    }

    /// A font installed or removed while Corta runs: a configured family
    /// that was missing takes now, and one removed falls back, without a
    /// relaunch. The verdicts cached since the last change are dropped first.
    func fontsChanged() {
        MonospacedFontCatalog.refresh()
        guard fontStyle.family != Configuration.systemFontFamily || fontStyle.options.cjkFamily != nil
        else { return }
        applyFont(size: fontSize, settle: true)
    }

    /// The pane closed.
    func stop() {
        for (name, _) in Self.observedNotifications {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        if let fontSetObserver { NotificationCenter.default.removeObserver(fontSetObserver) }
        fontSetObserver = nil
        isObserving = false
    }

    @objc func configurationChanged() {
        let configuration = ConfigurationStore.shared.configuration
        terminalView?.mouseOverrideModifier = configuration.mouseOverrideModifier
        // A zoom survives config changes; `resetFontSize` ends it. Style
        // and size apply together, so a reload that changes both re-points
        // the renderer, fits the window and resizes the child once.
        let size = isFontSizeZoomed ? fontSize : Configuration.fontSizeRange.clamped(configuration.fontSize)
        let style = FontStyle(configuration)
        if style != fontStyle || size != fontSize {
            fontStyle = style
            applyFont(size: size, settle: true, options: style.options)
        }
        session?.ambiguousWidthIsWide = configuration.ambiguousWidth == .wide
        invalidateDisplay()
    }

    @objc func appearanceChanged() { paletteStepped() }

    /// Also each step of a switch's blend. The session's defaults draw the
    /// canvas, so they follow the palette on screen, not the theme it is
    /// headed for; light or dark, which programs are told, turns only once
    /// the blend has landed (`AppearanceController.sessionIsDark`).
    @objc func paletteStepped(_ note: Notification? = nil) {
        guard let host else { return }
        if let window = note?.object as? NSWindow {
            guard host.view.window === window, !host.view.isHiddenOrHasHiddenAncestor else { return }
        }
        let variant = TerminalColorPalette.activeVariant
        let controller = AppearanceController.shared
        session?.updateTheme(colors: variant.dynamicColors, isDark: controller.sessionIsDark ?? controller.isDark)
        // Only the defaults: an OSC 4'd index is terminal state, and a
        // get-then-set would race the reader thread.
        session?.updateIndexedPaletteDefaults(to: variant.indexedPaletteDefaults.defaults)
        (host.view.window?.windowController as? TerminalWindowController)?.applyCanvasAppearance()
        (host.view as? PaneSurfaceView)?.refreshAppearance()
        host.splitController?.view.needsDisplay = true
        // Colours are baked into the instance buffer, so rebuild it all; a
        // forced frame alone kept the old glyph colours (dark on dark).
        terminalRenderer?.invalidate()
        // The hint above the prompt is re-presented by the frame drawn below.
        host.refreshFocusAppearance()
        terminalView?.applyCanvasBackground()
        invalidateDisplay()
        if host.view.window?.occlusionState.contains(.visible) == true, !host.view.isHiddenOrHasHiddenAncestor {
            terminalView?.drawNow()
        }
    }

    // MARK: - Font size

    /// A new backing scale needs a new atlas, or text goes soft; the cell box
    /// snaps to device pixels, so this uses the `setFont` path and refits.
    func rebuildAtlas(forBackingScale scale: CGFloat) {
        guard let terminalRenderer, scale > 0, scale != terminalRenderer.scale else { return }
        terminalRenderer.setFont(fontStyle.font(ofSize: fontSize), scale: scale)
        applyCellMetrics(settle: true)
    }

    /// Re-points the renderer and refits the grid; the window keeps its
    /// frame, and the remainder of a cell shows as background under the
    /// last row and past the last column. All font changes take this path,
    /// including settings and temporary zoom.
    ///
    /// `settle: false` is a step of a gesture still in progress — a pinch
    /// steps a point at a time, several a second — so the grid refits through
    /// the drag debounce until `settleFontChange()`.
    func setFontSize(_ newSize: CGFloat, settle: Bool = true) {
        let clamped = Configuration.fontSizeRange.clamped(newSize)
        guard clamped != fontSize else { return }
        applyFont(size: clamped, settle: settle)
    }

    /// The end of a gesture's run of `setFontSize(_:settle: false)`.
    func settleFontChange() {
        guard terminalRenderer != nil else { return }
        applyCellMetrics(settle: true)
    }

    /// Re-points the renderer at `size` in the current family — rather than
    /// rebuilding it, which made key repeat stutter — and follows with the
    /// cell metrics, within `Configuration.fontSizeRange` (10–24 pt).
    private func applyFont(size: CGFloat, settle: Bool, options: TextOptions? = nil) {
        fontSize = Configuration.fontSizeRange.clamped(size)
        // A failed pane has no renderer; its retry builds one at the
        // configured size.
        guard let terminalRenderer else { return }
        let scale = host?.view.window?.backingScaleFactor ?? terminalRenderer.scale
        terminalRenderer.setFont(fontStyle.font(ofSize: fontSize), scale: scale, options: options)
        applyCellMetrics(settle: settle)
    }

    /// After the renderer's metrics changed — size, family or backing scale —
    /// everything measured in cells follows: the view's cell box, the
    /// window's resize increments and minimum, then the grid.
    /// One path, so no source of a metrics change skips a step.
    private func applyCellMetrics(settle: Bool) {
        guard let host, let terminalRenderer else { return }
        let metrics = terminalRenderer.pointMetrics
        session?.updateBackingScale(Double(terminalRenderer.scale))
        terminalView?.cellSize = CGSize(width: metrics.cellWidth, height: metrics.cellHeight)
        // Before the window exists, initial sizing reads the new metrics.
        guard host.didSizeWindow, let window = host.view.window else {
            invalidateDisplay()
            return
        }
        // The window's increments and minimum are the selected tab's: a tab
        // behind it refits its own grid and leaves them alone.
        if host.splitController?.isSelectedTab ?? true {
            window.contentResizeIncrements = NSSize(width: metrics.cellWidth, height: metrics.cellHeight)
            host.splitController?.updateWindowMinSize()
        }
        host.resizeSessionToFitView(coalesce: !settle)
        invalidateDisplay()
    }
}
