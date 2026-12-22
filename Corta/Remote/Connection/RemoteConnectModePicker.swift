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

/// A single choice with a capsule for both the track and the selection.
/// Keep the native segmented picker as the accessibility representation.
struct RemoteConnectModePicker: View {
    @Binding var selection: RemoteConnectMode
    let isCompact: Bool

    @FocusState private var focused: RemoteConnectMode?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let terminal = L10n.text("ui.connect.mode.terminal")
        let files = L10n.text("ui.connect.mode.files")
        HStack(spacing: 0) {
            segment(.ssh, title: terminal)
            segment(.sftp, title: files)
        }
        .overlay {
            let right = direction == .leftToRight ? selection == .sftp : selection == .ssh
            ModeOverlay(right: right, reduceMotion: reduceMotion) {
                HStack(spacing: 0) {
                    label(terminal)
                    label(files)
                }
                .environment(\.layoutDirection, direction)
                .foregroundStyle(.white)
                .background(Color(nsColor: .controlAccentColor))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(2)
        .background(.fill.tertiary, in: .capsule)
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

    private func label(_ title: String) -> some View {
        // Both layers must use identical glyphs at identical positions.
        Text(title)
            .font(isCompact ? .body : .title3)
            .fontWeight(.medium)
            .lineLimit(1)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: isCompact ? 20 : 24)
    }

    private func segment(_ mode: RemoteConnectMode, title: String) -> some View {
        Button {
            selection = mode
        } label: {
            label(title).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.capsule)
        .focused($focused, equals: mode)
    }
}

/// Composite just the moving mask. The two sets of glyphs stay at fixed
/// positions, even when a second click reverses a slide in progress.
private struct ModeOverlay<Content: View>: NSViewRepresentable {
    let right: Bool
    let reduceMotion: Bool
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> Labels {
        let view = Labels(rootView: content())
        view.wantsLayer = true
        view.sizingOptions = []
        return view
    }

    func updateNSView(_ view: Labels, context: Context) {
        view.rootView = content()
        view.select(right: right, animated: !reduceMotion)
    }

    final class Labels: NSHostingView<Content> {
        private let capsule = CALayer()
        private var right = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            guard let layer else { return }
            let size = CGSize(width: bounds.width / 2, height: bounds.height)
            guard layer.mask !== capsule || capsule.bounds.size != size else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            capsule.removeAnimation(forKey: "slide")
            capsule.backgroundColor = NSColor.white.cgColor
            capsule.cornerRadius = size.height / 2
            capsule.frame = CGRect(origin: CGPoint(x: right ? size.width : 0, y: 0), size: size)
            layer.mask = capsule
            CATransaction.commit()
        }

        func select(right: Bool, animated: Bool) {
            guard right != self.right else {
                if !animated { capsule.removeAnimation(forKey: "slide") }
                return
            }
            self.right = right
            guard let layer, layer.mask === capsule, !bounds.isEmpty else { return }
            // On a reversal the model already holds the previous destination.
            let start = (capsule.presentation() ?? capsule).position.x
            let end = bounds.width * (right ? 0.75 : 0.25)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            capsule.position.x = end
            capsule.removeAnimation(forKey: "slide")
            guard animated, window?.isVisible == true, abs(start - end) > 0.5 else { return }
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.fromValue = start
            slide.toValue = end
            slide.duration = 0.2
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            if let rate = window?.screen?.maximumFramesPerSecond, rate >= 60 {
                slide.preferredFrameRateRange = .init(minimum: 60, maximum: Float(rate), preferred: Float(rate))
            }
            capsule.add(slide, forKey: "slide")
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
