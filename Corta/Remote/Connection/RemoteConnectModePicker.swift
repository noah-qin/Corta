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

/// A single choice with a Liquid Glass capsule track and sliding tinted glass
/// selection. Keep the native segmented picker as the accessibility representation.
struct RemoteConnectModePicker: View {
    @Binding var selection: RemoteConnectMode
    let isCompact: Bool

    @FocusState private var focused: RemoteConnectMode?
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let terminal = L10n.text("ui.connect.mode.terminal")
        let files = L10n.text("ui.connect.mode.files")
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: 0) {
                segment(.ssh, title: terminal)
                segment(.sftp, title: files)
            }
            .padding(2)
            .modifier(TrackGlass(opaque: reduceTransparency))
        }
        .frame(maxWidth: isCompact ? 224 : 240)
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            let leading = direction == .leftToRight ? KeyEquivalent.leftArrow : .rightArrow
            let next: RemoteConnectMode = press.key == leading ? .ssh : .sftp
            withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.15)) {
                selection = next
            }
            focused = next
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
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: isCompact ? 20 : 24)
            .contentShape(.capsule)
    }

    private func segment(_ mode: RemoteConnectMode, title: String) -> some View {
        let isSelected = selection == mode
        return Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.15)) {
                selection = mode
            }
        } label: {
            label(title, selected: isSelected)
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.capsule)
        .focused($focused, equals: mode)
        .background {
            if isSelected {
                if reduceTransparency {
                    Capsule().fill(Color.accentColor)
                } else {
                    Capsule()
                        .fill(.clear)
                        .glassEffect(.regular.tint(.accentColor).interactive(), in: .capsule)
                        .glassEffectID("selection", in: glassNamespace)
                }
            }
        }
    }
}

private struct TrackGlass: ViewModifier {
    let opaque: Bool

    func body(content: Content) -> some View {
        if opaque {
            content.background(.fill.tertiary, in: .capsule)
        } else {
            content.glassEffect(.regular, in: .capsule)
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
