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

/// Native buttons resolve the app's AccentColor (including user overrides).
/// Only floating controls use glass. Content groups share a stable, quiet surface.
enum CortaDesign {
    enum Colors {
        static let accent: Color = .accentColor
        static let statusRunning: Color = .green
        static let statusBusy: Color = .orange
        static let statusError: Color = .red
        static let surfaceFill: Color = .primary.opacity(0.045)
        static let surfaceBorder: Color = .primary.opacity(0.09)
    }

    enum Radius {
        static let control: CGFloat = 10
        static let card: CGFloat = 14
        static let panel: CGFloat = 18
        static let previewInset: CGFloat = 2.5
        static let previewMat = card + previewInset
        static let previewRing = previewMat + previewInset
    }

    enum Spacing {
        static let tight: CGFloat = 4
        static let item: CGFloat = 8
        static let row: CGFloat = 12
        static let section: CGFloat = 16
        static let compactSheet: CGFloat = 20
        static let sheet: CGFloat = 24
    }

    enum Metrics {
        static let compactTarget: CGFloat = 20
        static let target: CGFloat = 28
        static let circularButtonSmall: CGFloat = target
        static let circularButtonRegular: CGFloat = 32
        static let emptySymbol: CGFloat = 32
        static let emptyTextWidth: CGFloat = 360
        static let statusDot: CGFloat = 7
    }
}

/// Use the same foreground for text and symbols on a given accent.
struct CortaActionInk: ShapeStyle {
    var fill: Color?
    var fallback: Color = .primary
    var usesGlass = false

    func resolve(in environment: EnvironmentValues) -> Color {
        guard let fill else { return fallback }
        // Inactive glass loses its tint. Solid accessibility fills keep it.
        if usesGlass && !environment.appearsActive { return .primary }
        return Self.prefersBlack(fill.resolve(in: environment)) ? .black : .white
    }

    nonisolated static func prefersBlack(_ color: Color.Resolved) -> Bool {
        // Display P3 accents can have negative extended-sRGB channels.
        // Compare black and white against the bounded linear sRGB color.
        func channel(_ value: Float) -> Float { min(1, max(0, value)) }
        let luminance = 0.2126 * channel(color.linearRed)
            + 0.7152 * channel(color.linearGreen)
            + 0.0722 * channel(color.linearBlue)
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
    }

    static let appKitAccentInk = NSColor(name: nil) { appearance in
        var ink = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return }
            let color = Color.Resolved(red: Float(accent.redComponent),
                                       green: Float(accent.greenComponent),
                                       blue: Float(accent.blueComponent))
            ink = prefersBlack(color) ? .black : .white
        }
        return ink
    }
}

/// A prominent button supplies its own foreground unless the style is
/// applied to the label. Leave disabled and inactive text to the system.
private struct CortaPrimaryGlassStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.appearsActive) private var active

    func makeBody(configuration: PrimitiveButtonStyleConfiguration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            if enabled && active {
                configuration.label.foregroundStyle(CortaActionInk(fill: .accentColor))
            } else {
                configuration.label
            }
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
    }
}

/// Consistent status indicator replacing raw Unicode bullets across sidebars,
/// popovers, and settings rows.
struct CortaStatusDot: View {
    enum State: Equatable {
        case running
        case booting
        case idle
    }

    let state: State
    var size: CGFloat = CortaDesign.Metrics.statusDot

    private var color: Color {
        switch state {
        case .running: CortaDesign.Colors.statusRunning
        case .booting: CortaDesign.Colors.statusBusy
        case .idle: Color.secondary.opacity(0.4)
        }
    }

    private var showsHalo: Bool {
        state == .running || state == .booting
    }

    var body: some View {
        ZStack {
            if showsHalo {
                Circle()
                    .fill(color.opacity(0.24))
                    .frame(width: size + 6, height: size + 6)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size + 6, height: size + 6)
        .accessibilityHidden(true)
    }
}

/// Circular Liquid Glass icon button following Apple's macOS 26 HIG:
/// - Exact `size × size` circular geometry with interactive Liquid Glass.
/// - Inactive glass stays monochromatic/translucent (semantic red foreground
///   only for destructive roles — never tinted red glass).
/// - Active state uses restrained accent-tinted interactive glass.
struct CortaCircularGlassButton: View {
    var foreground: Color = .primary
    let symbol: String
    let help: String
    var size: CGFloat = CortaDesign.Metrics.circularButtonRegular
    var iconSize: CGFloat = 12.5
    var isActive: Bool = false
    var solidWhenActive = false
    var tint: Color?
    var role: ButtonRole?
    var disabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var activeColor: Color {
        tint ?? CortaDesign.Colors.accent
    }

    private var inactiveForeground: Color {
        if disabled { return Color.secondary.opacity(0.35) }
        if role == .destructive { return CortaDesign.Colors.statusError }
        return foreground
    }

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(CortaActionInk(
                    fill: isActive ? activeColor : nil,
                    fallback: inactiveForeground,
                    usesGlass: !reduceTransparency && !(solidWhenActive && isActive)))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(CircularGlassSurface(
            isActive: isActive,
            activeColor: activeColor,
            opaque: reduceTransparency || (solidWhenActive && isActive),
            increaseContrast: contrast == .increased))
        .help(help)
        .disabled(disabled)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct CircularGlassSurface: ViewModifier {
    let isActive: Bool
    let activeColor: Color
    let opaque: Bool
    let increaseContrast: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive {
            if opaque {
                content
                    .background(activeColor, in: .circle)
                    .overlay {
                        if increaseContrast {
                            Circle().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                        }
                    }
            } else {
                content
                    .glassEffect(.regular.tint(activeColor).interactive(), in: .circle)
                    .overlay {
                        if increaseContrast {
                            Circle().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                        }
                    }
            }
        } else {
            content
                .cortaInteractiveGlass(
                    in: .circle,
                    opaque: opaque,
                    increaseContrast: increaseContrast)
        }
    }
}

/// Non-glass circular icon button for Content Layer rows (scrolling lists and
/// cards) so Liquid Glass is never stacked on top of Liquid Glass.
struct CortaContentIconButton: View {
    let symbol: String
    let help: String
    var size = CortaDesign.Metrics.target
    var iconSize: CGFloat = 10
    var role: ButtonRole?
    var disabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    private var foregroundColor: Color {
        if disabled { return Color.secondary.opacity(0.35) }
        if role == .destructive { return CortaDesign.Colors.statusError }
        return isHovered ? Color.primary : Color.secondary
    }

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(
                    isHovered && !disabled ? Color.primary.opacity(0.08) : Color.clear,
                    in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .disabled(disabled)
        .accessibilityLabel(help)
    }
}

/// Clean continuous rounded card for sheets and popovers that stays properly
/// sized inside `NSHostingController` without collapsing like `Form(.grouped)`.
struct CortaGlassFormCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cortaContentSurface()
    }
}

private struct CortaContentSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: CortaDesign.Radius.card, style: .continuous)
        content
            .background(CortaDesign.Colors.surfaceFill, in: shape)
            .overlay {
                shape.strokeBorder(
                    contrast == .increased ? Color.primary.opacity(0.45) : CortaDesign.Colors.surfaceBorder,
                    lineWidth: contrast == .increased ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}

/// A glass bezel loses its accent when the window resigns key. An explicit
/// title color would otherwise stay black on the dimmed dark material.
class CortaGlassButton: NSButton {
    private var focusObservers: [NSObjectProtocol] = []
    private var usesAccentTitle = false

    isolated deinit {
        focusObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeFocus()
    }

    func applyCortaGlass(primary: Bool) {
        bezelStyle = .glass
        controlSize = .large
        bezelColor = primary ? .controlAccentColor : nil
        tintProminence = primary ? .primary : .none
        observeFocus()
    }

    private func observeFocus() {
        let center = NotificationCenter.default
        focusObservers.forEach(center.removeObserver)
        focusObservers.removeAll()
        if tintProminence == .primary, let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                focusObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshTitle() }
                })
            }
        }
        refreshTitle()
    }

    private func refreshTitle() {
        let accented = tintProminence == .primary && window?.isKeyWindow == true
        guard usesAccentTitle != accented else { return }
        usesAccentTitle = accented

        // Glass buttons ignore contentTintColor for their titles.
        let text = NSMutableAttributedString(attributedString: attributedTitle)
        let range = NSRange(location: 0, length: text.length)
        if accented {
            text.addAttribute(.foregroundColor, value: CortaActionInk.appKitAccentInk, range: range)
        } else {
            text.removeAttribute(.foregroundColor, range: range)
        }
        attributedTitle = text
    }
}

extension View {
    func cortaSelectionMark(_ selected: Bool) -> some View {
        overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.primary)
                    .background(Color(nsColor: .controlBackgroundColor), in: .circle)
                    .padding(CortaDesign.Spacing.item)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
    }

    func cortaIconTarget() -> some View {
        frame(minWidth: CortaDesign.Metrics.target, minHeight: CortaDesign.Metrics.target)
            .contentShape(.rect)
    }

    func cortaContentSurface() -> some View {
        modifier(CortaContentSurface())
    }

    /// Primary capsule Liquid Glass action button following `Color.accentColor`.
    func cortaPrimaryGlassButton() -> some View {
        buttonStyle(CortaPrimaryGlassStyle())
    }

    /// Secondary capsule Liquid Glass action button.
    func cortaSecondaryGlassButton() -> some View {
        buttonStyle(.glass)
            .buttonBorderShape(.capsule)
    }

    /// Interactive Liquid Glass surface with Reduce Transparency and Increase
    /// Contrast fallbacks aligned with Apple's macOS 26 HIG.
    @ViewBuilder
    func cortaInteractiveGlass<S: InsettableShape>(
        in shape: S,
        opaque: Bool,
        increaseContrast: Bool = false
    ) -> some View {
        if opaque {
            background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(
                    shape.strokeBorder(
                        increaseContrast ? Color.primary.opacity(0.45) : CortaDesign.Colors.surfaceBorder,
                        lineWidth: increaseContrast ? 1 : 0.5))
        } else {
            glassEffect(.regular.interactive(), in: shape)
                .overlay {
                    if increaseContrast {
                        shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                    }
                }
        }
    }
}

extension NSAlert {
    /// For irreversible decisions, Return must not resolve the alert.
    func requireExplicitChoice(cancel: NSButton) {
        window.defaultButtonCell = nil
        for button in buttons { button.keyEquivalent = button === cancel ? "\u{1B}" : "" }
        window.initialFirstResponder = cancel
    }
}
