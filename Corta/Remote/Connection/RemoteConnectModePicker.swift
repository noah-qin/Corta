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

/// A single choice with a capsule track and one crisp `NSGlassEffectView` pill
/// driven by Core Animation for a sharp, 120fps slide with no glass-merging
/// bleed. Keep the native segmented picker as the accessibility representation.
struct RemoteConnectModePicker: View {
    @Binding var selection: RemoteConnectMode
    let isCompact: Bool

    @FocusState private var focused: RemoteConnectMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let terminal = L10n.text("ui.connect.mode.terminal")
        let files = L10n.text("ui.connect.mode.files")
        let right = direction == .leftToRight ? selection == .sftp : selection == .ssh
        HStack(spacing: 0) {
            segment(.ssh, title: terminal)
            segment(.sftp, title: files)
        }
        .background {
            SlidingGlassPill(
                right: right,
                reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(2)
        .background(.fill.tertiary, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: isCompact ? 224 : 240)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let leading = direction == .leftToRight ? KeyEquivalent.leftArrow : .rightArrow
            selection = press.key == leading ? .ssh : .sftp
            focused = selection
            return .handled
        }
        .accessibilityRepresentation {
            Picker(L10n.text("ui.connect.modeLabel"), selection: $selection) {
                Text(terminal).tag(RemoteConnectMode.ssh)
                Text(files).tag(RemoteConnectMode.sftp)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("connect-mode")
        }
    }

    private func label(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(isCompact ? .body : .title3)
            .fontWeight(.medium)
            .lineLimit(1)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: isCompact ? 20 : 24)
            .contentShape(.capsule)
    }

    private func segment(_ mode: RemoteConnectMode, title: String) -> some View {
        Button {
            selection = mode
        } label: {
            label(title, selected: selection == mode)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.capsule)
        .focused($focused, equals: mode)
    }
}

private struct SlidingGlassPill: NSViewRepresentable {
    let right: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool

    func makeNSView(context: Context) -> TrackView {
        let view = TrackView()
        view.update(right: right, animated: false, reduceTransparency: reduceTransparency)
        return view
    }

    func updateNSView(_ view: TrackView, context: Context) {
        view.update(right: right, animated: !reduceMotion, reduceTransparency: reduceTransparency)
    }

    final class TrackView: NSView {
        private let glass = NSGlassEffectView()
        private let opaquePill = NSView()
        private var lastSize: CGSize = .zero
        private var right = false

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
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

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

        override func layout() {
            super.layout()
            guard !bounds.isEmpty, bounds.size != lastSize else { return }
            lastSize = bounds.size
            let half = bounds.width / 2
            let target = CGRect(x: right ? half : 0, y: 0, width: half, height: bounds.height)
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

        func update(right: Bool, animated: Bool, reduceTransparency: Bool) {
            glass.isHidden = reduceTransparency
            opaquePill.isHidden = !reduceTransparency
            guard right != self.right else {
                if !animated {
                    glass.layer?.removeAnimation(forKey: "slide")
                    opaquePill.layer?.removeAnimation(forKey: "slide")
                }
                return
            }
            self.right = right
            guard !bounds.isEmpty else { return }
            let activeLayer = (reduceTransparency ? opaquePill : glass).layer
            let startX = (activeLayer?.presentation() ?? activeLayer)?.position.x
            let half = bounds.width / 2
            let target = CGRect(x: right ? half : 0, y: 0, width: half, height: bounds.height)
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

/// A mode change affects visibility, never the form's fitting size.
/// Keep inactive controls out of mouse, keyboard and VoiceOver navigation.
struct RemoteConnectModeVisibility: ViewModifier {
    let visible: Bool

    func body(content: Content) -> some View {
        content
            .disabled(!visible)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            .opacity(visible ? 1 : 0)
    }
}
