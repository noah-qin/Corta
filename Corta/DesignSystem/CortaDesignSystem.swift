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

/// Single source of truth for Corta's macOS 26 Liquid Glass design tokens.
/// All interactive accents follow `Color.accentColor` so every sheet, popover,
/// sidebar, and settings view renders the exact same tint, corner scale, and
/// glass material.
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
        static let sheet: CGFloat = 20
    }

    enum Metrics {
        static let circularButtonSmall: CGFloat = 26
        static let circularButtonRegular: CGFloat = 32
        static let statusDot: CGFloat = 7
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
                .foregroundStyle(isActive ? Color.white : inactiveForeground)
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(CircularGlassSurface(
            isActive: isActive,
            activeColor: activeColor,
            opaque: reduceTransparency,
            increaseContrast: contrast == .increased))
        .help(help)
        .disabled(disabled)
        .accessibilityLabel(help)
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
    var size: CGFloat = 24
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

/// Capsule Liquid Glass segmented control powered by a 120fps Core Animation
/// `NSGlassEffectView` sliding pill with native segmented accessibility.
struct CortaGlassSegmentedControl<Selection: Hashable>: View {
    struct Option: Identifiable {
        let selection: Selection
        let title: String
        var id: Selection { selection }
    }

    @Binding var selection: Selection
    let options: [Option]
    var accessibilityLabel: String = ""
    var height: CGFloat = 24
    var font: Font = .system(size: 12, weight: .medium)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var layoutDirection

    private var selectedIndex: Int {
        options.firstIndex(where: { $0.selection == selection }) ?? 0
    }

    private var visualIndex: Int {
        guard layoutDirection == .rightToLeft else { return selectedIndex }
        return max(0, options.count - 1 - selectedIndex)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = option.selection == selection
                Button {
                    selection = option.selection
                } label: {
                    Text(option.title)
                        .font(font)
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .padding(.horizontal, 10)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .background {
            if !options.isEmpty {
                CortaSlidingGlassPill(
                    index: visualIndex,
                    count: options.count,
                    reduceMotion: reduceMotion,
                    reduceTransparency: reduceTransparency
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .padding(2)
        .background(.fill.tertiary, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityRepresentation {
            Picker(accessibilityLabel, selection: $selection) {
                ForEach(options) { option in
                    Text(option.title).tag(option.selection)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

private struct CortaSlidingGlassPill: NSViewRepresentable {
    let index: Int
    let count: Int
    let reduceMotion: Bool
    let reduceTransparency: Bool

    func makeNSView(context: Context) -> TrackView {
        let view = TrackView()
        view.update(index: index, count: count, animated: false, reduceTransparency: reduceTransparency)
        return view
    }

    func updateNSView(_ view: TrackView, context: Context) {
        view.update(index: index, count: count, animated: !reduceMotion, reduceTransparency: reduceTransparency)
    }

    final class TrackView: NSView {
        private let glass = NSGlassEffectView()
        private let opaquePill = NSView()
        private var lastSize: CGSize = .zero
        private var lastIndex = 0
        private var lastCount = 1

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            glass.wantsLayer = true
            glass.style = .regular
            glass.tintColor = NSColor(named: "AccentColor") ?? .systemBlue
            opaquePill.wantsLayer = true
            addSubview(glass)
            addSubview(opaquePill)
            refreshColors()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshColors()
        }

        private func refreshColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor(named: "AccentColor") ?? .systemBlue
                glass.tintColor = accent
                opaquePill.layer?.backgroundColor = accent.cgColor
            }
        }

        private func segmentFrame(index: Int, count: Int) -> CGRect {
            let safeCount = max(1, count)
            let clamped = min(max(0, index), safeCount - 1)
            let width = bounds.width / CGFloat(safeCount)
            return CGRect(x: CGFloat(clamped) * width, y: 0, width: width, height: bounds.height)
        }

        override func layout() {
            super.layout()
            guard !bounds.isEmpty, bounds.size != lastSize else { return }
            lastSize = bounds.size
            let target = segmentFrame(index: lastIndex, count: lastCount)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glass.layer?.removeAnimation(forKey: "slide")
            opaquePill.layer?.removeAnimation(forKey: "slide")
            glass.cornerRadius = bounds.height / 2
            opaquePill.layer?.cornerRadius = bounds.height / 2
            glass.frame = target
            opaquePill.frame = target
            CATransaction.commit()
        }

        func update(index: Int, count: Int, animated: Bool, reduceTransparency: Bool) {
            glass.isHidden = reduceTransparency
            opaquePill.isHidden = !reduceTransparency
            let changed = index != lastIndex || count != lastCount
            guard changed else {
                if !animated {
                    glass.layer?.removeAnimation(forKey: "slide")
                    opaquePill.layer?.removeAnimation(forKey: "slide")
                }
                return
            }
            lastIndex = index
            lastCount = max(1, count)
            guard !bounds.isEmpty else { return }
            let activeLayer = (reduceTransparency ? opaquePill : glass).layer
            let startX = (activeLayer?.presentation() ?? activeLayer)?.position.x
            let target = segmentFrame(index: lastIndex, count: lastCount)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            glass.layer?.removeAnimation(forKey: "slide")
            opaquePill.layer?.removeAnimation(forKey: "slide")
            glass.frame = target
            opaquePill.frame = target
            let endX = activeLayer?.position.x
            guard animated, window?.isVisible == true,
                let startX, let endX, abs(startX - endX) > 0.5
            else { return }
            let slide = CASpringAnimation(keyPath: "position.x")
            slide.fromValue = startX
            slide.toValue = endX
            slide.mass = 1
            slide.stiffness = 380
            slide.damping = 32
            slide.duration = slide.settlingDuration
            if let rate = window?.screen?.maximumFramesPerSecond, rate >= 60 {
                slide.preferredFrameRateRange = .init(minimum: 60, maximum: Float(rate), preferred: Float(rate))
            }
            glass.layer?.add(slide, forKey: "slide")
            opaquePill.layer?.add(slide, forKey: "slide")
        }
    }
}

/// Clean continuous rounded card for sheets and popovers that stays properly
/// sized inside `NSHostingController` without collapsing like `Form(.grouped)`.
struct CortaGlassFormCard<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            CortaDesign.Colors.surfaceFill,
            in: .rect(cornerRadius: CortaDesign.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: CortaDesign.Radius.card, style: .continuous)
                .strokeBorder(
                    contrast == .increased ? Color.primary.opacity(0.45) : CortaDesign.Colors.surfaceBorder,
                    lineWidth: contrast == .increased ? 1 : 0.5)
        }
    }
}

extension View {
    /// Primary capsule Liquid Glass action button following `Color.accentColor`.
    func cortaPrimaryGlassButton() -> some View {
        buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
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
