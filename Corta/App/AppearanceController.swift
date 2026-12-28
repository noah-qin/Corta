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

/// Resolves the theme and appearance into the live colour variant, and
/// follows Dark Mode while running. KVO on `NSApp.effectiveAppearance`,
/// not `AppleInterfaceThemeChanged`, which fires before AppKit updates.
@MainActor
final class AppearanceController: NSObject {
    static let shared = AppearanceController()

    /// Posted when the variant changes; the system can change it with no
    /// config change.
    static let didChange = Notification.Name("dev.noahqin.Corta.appearanceDidChange")

    private var appearanceObservation: NSKeyValueObservation?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(configurationChanged),
            name: ConfigurationStore.didChange, object: nil)
    }

    /// Once `NSApp` exists, from `applicationDidFinishLaunching`; a second
    /// call changes nothing.
    func start() {
        guard appearanceObservation == nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(motionChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        // AppKit re-sends this when an accessibility display option such as
        // Increase Contrast changes, even with Light or Dark forced.
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        apply()
    }

    /// Built-in or custom, one per appearance; an unknown name falls back
    /// to the default.
    var theme: Theme { Theme.selected(in: ConfigurationStore.shared.configuration) }

    /// `auto` asks AppKit, so it follows Dark Mode.
    var isDark: Bool {
        switch ConfigurationStore.shared.configuration.appearance {
        case .light: return false
        case .dark: return true
        case .auto:
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }

    /// Posted for each step of a palette transition. Panes hand the step's
    /// default colours to their sessions, which draw the canvas with them;
    /// light or dark (`sessionIsDark`) holds until the blend lands.
    static let paletteDidStep = Notification.Name("dev.noahqin.Corta.paletteDidStep")

    /// The variant the windows are headed for, so a change can blend to the next.
    private var appliedVariant: Theme.Variant?
    /// A palette transition under way: from where the canvas is, to where
    /// it is headed, since when.
    private struct Blend {
        var from: Theme.Variant
        var to: Theme.Variant
        var start: CFTimeInterval
    }
    private var blend: Blend?
    private var blendTimers: [AnimationDisplayLink] = []
    /// Light or dark as the sessions are told it (the mode 2031 report).
    /// It turns once the canvas has arrived, not as a blend starts: a
    /// program that re-reads the background (OSC 11) on the report then
    /// reads the new theme's, not the first step of the blend.
    private(set) var sessionIsDark: Bool?
    static let blendDuration: CFTimeInterval = 0.2

    func apply() {
        let variant = theme.variant(dark: isDark)
        let previous = appliedVariant
        appliedVariant = variant
        // An explicit choice applies app-wide so the chrome matches; nil
        // follows macOS.
        let forced: NSAppearance?
        switch ConfigurationStore.shared.configuration.appearance {
        case .auto: forced = nil
        case .light: forced = NSAppearance(named: .aqua)
        case .dark: forced = NSAppearance(named: .darkAqua)
        }
        if let previous, previous != variant, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            NSApp.windows.contains(where: { $0.isVisible && $0.occlusionState.contains(.visible) }) {
            // Before the appearance flips, so the fade starts from the old chrome.
            crossfadeWindows()
            if sessionIsDark == nil { sessionIsDark = previous.isDarkBackground }
            beginBlend(to: variant, in: (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView)
        } else if previous != variant || blend == nil {
            endBlend()
            TerminalColorPalette.apply(variant)
            sessionIsDark = isDark
        }
        if NSApp.appearance != forced { NSApp.appearance = forced }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// The chrome takes new colours with this run-loop pass and the Metal
    /// canvas a frame or two later (D25), so a switch showed a light band
    /// over a dark canvas for a frame. Each window dissolves from its old
    /// picture instead, titlebar included, while `beginBlend` carries the
    /// canvas and the band it shares a colour with across the same span.
    private func crossfadeWindows() {
        for window in NSApp.windows where window.isVisible && window.occlusionState.contains(.visible) {
            guard let layer = (window.contentView?.superview ?? window.contentView)?.layer else { continue }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Self.blendDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "corta.appearance")
        }
    }

    /// Steps the palette from what is on screen to `target`: a jump would
    /// land the canvas a frame apart from the chrome.
    func beginBlend(to target: Theme.Variant, in view: NSView?) {
        blend = Blend(from: TerminalColorPalette.activeVariant, to: target, start: CACurrentMediaTime())
        // A new target also needs a new completion deadline on an occluded display.
        blendTimers.forEach { $0.invalidate() }
        var views = NSApp.windows.filter { $0.isVisible && $0.occlusionState.contains(.visible) }
            .compactMap(\.contentView)
        if views.isEmpty, let view { views = [view] }
        guard !views.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return finishBlend(target)
        }
        blendTimers = views.map { target in
            AnimationDisplayLink(view: target, duration: Self.blendDuration) { [weak self, weak target] _ in
                self?.stepBlend(window: target?.window)
            }
        }
    }

    @objc private func motionChanged() {
        guard NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for window in NSApp.windows {
            (window.contentView?.superview ?? window.contentView)?.layer?.removeAnimation(forKey: "corta.appearance")
        }
        guard let target = blend?.to else { return }
        finishBlend(target)
    }

    static func blendProgress(elapsed: CFTimeInterval) -> Float {
        let progress = Float(min(1, max(0, elapsed / blendDuration)))
        return progress * progress * (3 - 2 * progress)
    }

    private func finishBlend(_ target: Theme.Variant) {
        endBlend()
        TerminalColorPalette.apply(target)
        sessionIsDark = isDark
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func stepBlend(window: NSWindow?) {
        guard let blend else { return endBlend() }
        let elapsed = CACurrentMediaTime() - blend.start
        guard elapsed < Self.blendDuration else { return finishBlend(blend.to) }
        guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
        TerminalColorPalette.apply(blend.from.mixed(with: blend.to, by: Self.blendProgress(elapsed: elapsed)))
        NotificationCenter.default.post(name: Self.paletteDidStep, object: window)
    }

    private func endBlend() {
        blendTimers.forEach { $0.invalidate() }
        blendTimers = []
        blend = nil
    }

    @objc private func configurationChanged() { apply() }
}
