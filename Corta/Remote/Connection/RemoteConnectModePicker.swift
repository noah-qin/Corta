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

/// A single choice with a Liquid Glass capsule track and one persistent
/// sliding tinted glass pill. Keep the native segmented picker as the
/// accessibility representation.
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
        .padding(2)
        .background {
            GlassEffectContainer(spacing: 0) {
                ZStack {
                    track
                    GeometryReader { proxy in
                        let half = proxy.size.width / 2
                        thumb
                            .frame(width: half, height: proxy.size.height)
                            .offset(x: right ? half : 0)
                            .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: selection)
                    }
                    .padding(2)
                }
            }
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

    @ViewBuilder
    private var track: some View {
        if reduceTransparency {
            Capsule().fill(.fill.tertiary)
        } else {
            Capsule().fill(.clear).glassEffect(.regular, in: .capsule)
        }
    }

    @ViewBuilder
    private var thumb: some View {
        if reduceTransparency {
            Capsule().fill(Color.accentColor)
        } else {
            Capsule().fill(.clear).glassEffect(.regular.tint(.accentColor), in: .capsule)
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
