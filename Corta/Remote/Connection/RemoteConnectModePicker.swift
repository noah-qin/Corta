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

import SwiftUI

struct RemoteConnectModePicker: View {
    @Binding var selection: RemoteConnectMode
    let isCompact: Bool

    var body: some View {
        CortaGlassSegmentedControl(
            selection: $selection,
            options: [
                .init(selection: .ssh, title: L10n.text("ui.connect.mode.terminal")),
                .init(selection: .sftp, title: L10n.text("ui.connect.mode.files")),
            ],
            accessibilityLabel: L10n.text("ui.connect.modeLabel"),
            identifier: "connect-mode",
            height: isCompact ? CortaDesign.Metrics.compactTarget : 24,
            font: (isCompact ? Font.body : .title3).weight(.medium))
        .frame(maxWidth: isCompact ? 224 : 240)
    }
}

/// Reserve the same height for either mode, with a distinct destination
/// for Files and no hidden interactive control in the tab order.
struct RemoteConnectDestination: View {
    let mode: RemoteConnectMode
    @Binding var inNewWindow: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            Toggle(L10n.text("ui.connect.inNewWindow"), isOn: $inNewWindow)
                .accessibilityIdentifier("connect-new-window")
                .modifier(RemoteConnectModeVisibility(visible: mode == .ssh))
            Label(L10n.text("ui.connect.sftp.title"), systemImage: "folder")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                .modifier(RemoteConnectModeVisibility(visible: mode == .sftp))
        }
        // Shorter translations can leave a gap after the last suggestion.
        // Give that space to the destination row and yield it before scrolling hosts.
        .frame(maxHeight: CortaDesign.Metrics.target, alignment: .leading)
        .layoutPriority(-2)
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
