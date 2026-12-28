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

/// A save/status report shared by every "state plus one action" row on the
/// settings page: the overall save line, the font's resolution, shell
/// integration, directory history, and the notification-permission notice.
///
/// **Why an icon and a word, never a colour alone.** A green tick and a red
/// cross are the same shape to a person who cannot separate those hues, and
/// this is the only report several of these rows make. `StatusRowView`
/// carries the symbol as the primary signal, the message as the detail, and
/// tint as the third and least load-bearing one.
struct RowStatus: Equatable {
    enum Kind: Equatable { case none, saved, adjusted, failed }
    var kind: Kind = .none
    var message: String = ""
    var actionTitle: String?
    var secondaryActionTitle: String?
}

/// The one line on the settings page that says what just happened — reused
/// for the overall save line, the font's resolution, shell integration,
/// directory history and the notification-permission notice.
///
/// **Why it exists.** Every control on the settings page writes the config
/// file the moment it changes, which is the right behaviour and was also
/// completely silent: a saved change, a value quietly clamped, and a write
/// that failed outright all looked identical.
struct StatusRowView: View {
    let status: RowStatus
    var action: (() -> Void)?
    var secondaryAction: (() -> Void)?
    var maximumLines: Int? = 1
    var inBar = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(
                        contrast == .increased ? AnyShapeStyle(.primary) : tint)
            }
            Text(status.message)
                .font(.system(size: NSFont.smallSystemFontSize))
                .foregroundStyle(.primary)
                .lineLimit(maximumLines)
                .truncationMode(.tail)
                .help(status.message)
            if let actionTitle = status.actionTitle, let action {
                statusButton(actionTitle, action: action)
                    .controlSize(.small)
            }
            if let title = status.secondaryActionTitle, let secondaryAction {
                statusButton(title, action: secondaryAction)
                    .controlSize(.small)
            }
        }
        .frame(minHeight: 17, alignment: .leading)
        // `.contain`, not `.ignore`: ignoring the children hid the buttons, so
        // VoiceOver read the status and could not press Install or Remove.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(status.message.isEmpty ? "" : status.message)
        .onChange(of: status) { _, newValue in
            guard !newValue.message.isEmpty, NSWorkspace.shared.isVoiceOverEnabled else { return }
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [
                    .announcement: newValue.message,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
        }
    }

    @ViewBuilder
    private func statusButton(_ title: String, action: @escaping () -> Void) -> some View {
        let button = Button(title, action: action)
        if inBar {
            button.cortaSecondaryGlassButton()
        } else {
            button.buttonStyle(.borderless)
        }
    }

    private var symbol: String? {
        switch status.kind {
        case .none: nil
        case .saved: "checkmark.circle.fill"
        case .adjusted: "info.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    /// Colour, used only to reinforce a symbol that already says the same
    /// thing. Not `systemGreen`/`systemRed`: the pair is the classic
    /// indistinguishable one, and neither hue adds anything the tick and the
    /// triangle have not already said.
    private var tint: AnyShapeStyle {
        switch status.kind {
        case .none, .saved: AnyShapeStyle(.secondary)
        case .adjusted: AnyShapeStyle(CortaDesign.Colors.accent)
        case .failed: AnyShapeStyle(SwiftUI.Color.orange)
        }
    }
}
