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
    var accessibilityLabel: String
    var identifier: String?
    var height: CGFloat = 24
    var font: Font = .system(size: 12, weight: .medium)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection

    @FocusState private var focus: Selection?

    static func trackBorder(_ contrast: ColorSchemeContrast) -> (opacity: Double, width: CGFloat) {
        contrast == .increased ? (0.45, 1) : (0.08, 0.5)
    }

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
                        .foregroundStyle(CortaActionInk(
                            fill: isSelected ? .accentColor : nil,
                            usesGlass: !reduceTransparency))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
                        .frame(maxWidth: .infinity, minHeight: height)
                        .padding(.horizontal, 10)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .focused($focus, equals: option.selection)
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
            let border = Self.trackBorder(contrast)
            Capsule()
                .strokeBorder(.primary.opacity(border.opacity), lineWidth: border.width)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let leading: KeyEquivalent = layoutDirection == .rightToLeft ? .rightArrow : .leftArrow
            let index = selectedIndex + (press.key == leading ? -1 : 1)
            guard options.indices.contains(index) else { return .ignored }
            selection = options[index].selection
            focus = selection
            return .handled
        }
        .accessibilityRepresentation {
            Picker(accessibilityLabel, selection: $selection) {
                ForEach(options) { option in
                    Text(option.title).tag(option.selection)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier(identifier ?? accessibilityLabel)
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
            glass.tintColor = NSColor.controlAccentColor
            opaquePill.wantsLayer = true
            addSubview(glass)
            addSubview(opaquePill)
            refreshColors()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            refreshColors()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshColors()
        }

        private func refreshColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor.controlAccentColor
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
            refreshColors()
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
