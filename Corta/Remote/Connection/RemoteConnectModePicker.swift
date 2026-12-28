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

import CortaTerminal
import SwiftUI

/// Describes what an SSH connection will replace (or that it can only open a
/// new window), captured when the dialog opens.
nonisolated struct RemoteConnectTarget: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case replacePane(label: String, hasOutput: Bool, requiresConfirmation: Bool, isConnected: Bool)
        case newWindowOnly
    }

    let kind: Kind

    static let newWindowOnly = Self(kind: .newWindowOnly)

    var canReplacePane: Bool {
        if case .replacePane = kind { return true }
        return false
    }

    func summary(inNewWindow: Bool) -> String {
        guard !inNewWindow, case .replacePane(let label, let hasOutput, let requiresConfirmation, _) = kind else {
            return L10n.text("ui.connect.dest.newWindow")
        }
        if requiresConfirmation {
            return L10n.format("ui.connect.dest.replaceConfirm", label)
        }
        if hasOutput {
            return L10n.format("ui.connect.dest.replaceWithOutput", label)
        }
        return L10n.format("ui.connect.dest.replaceIdle", label)
    }
}

/// Single source of truth connecting the active mode, button label, enabled
/// state, Return default action, and actual destination.
nonisolated enum RemoteConnectPrimaryAction: Equatable, Sendable {
    case browsePaneFiles
    case browseEnteredHost
    case connectInPaneChoice
    case connectReplacingPane
    case connectInNewWindow
}

nonisolated enum RemoteConnectRouting {
    struct Context: Equatable, Sendable {
        let mode: RemoteConnectMode
        let fields: SSHTargetFields
        let hasPaneFiles: Bool
        let inNewWindow: Bool
        let target: RemoteConnectTarget
        let isPaneChoice: Bool
    }

    struct Resolution: Equatable, Sendable {
        let action: RemoteConnectPrimaryAction
        let enabled: Bool
        let buttonTitle: String
    }

    struct ExecutionCallbacks {
        var openPaneFiles: () -> Void
        var openSFTP: (SSHTarget) -> Void
        var selectPanePreset: (Preset) -> Void
        var replacePane: (Preset) -> Void
        var openNewWindow: (Preset) -> Void
    }

    static func resolve(_ context: Context) -> Resolution {
        switch context.mode {
        case .sftp:
            if context.fields.isEmpty {
                let enabled = context.hasPaneFiles && !context.fields.hasInvalidPort
                return Resolution(
                    action: .browsePaneFiles,
                    enabled: enabled,
                    buttonTitle: L10n.text("ui.connect.browsePaneFiles"))
            }
            return Resolution(
                action: .browseEnteredHost,
                enabled: context.fields.inputProblem == nil,
                buttonTitle: L10n.text("ui.connect.action.browseFiles"))
        case .ssh:
            let enabled = !context.fields.isEmpty && context.fields.inputProblem == nil
            if context.isPaneChoice {
                return Resolution(
                    action: .connectInPaneChoice,
                    enabled: enabled,
                    buttonTitle: L10n.text("sftp.host.connect"))
            }
            let opensNewWindow = context.inNewWindow || !context.target.canReplacePane
            return Resolution(
                action: opensNewWindow ? .connectInNewWindow : .connectReplacingPane,
                enabled: enabled,
                buttonTitle: L10n.text(
                    opensNewWindow ? "ui.connect.action.connectNewWindow" : "sftp.host.connect"))
        }
    }

    static func execute(
        _ context: Context, capturedPaneExists: Bool = false, callbacks: ExecutionCallbacks
    ) -> SSHTarget.Problem? {
        let resolution = resolve(context)
        guard resolution.enabled else {
            return context.fields.isEmpty ? .host : context.fields.inputProblem
        }
        if resolution.action == .browsePaneFiles {
            callbacks.openPaneFiles()
            return nil
        }
        let parsed: SSHTarget
        switch context.fields.target {
        case .success(let value): parsed = value
        case .failure(let problem): return problem
        }
        switch resolution.action {
        case .browsePaneFiles:
            callbacks.openPaneFiles()
        case .browseEnteredHost:
            callbacks.openSFTP(parsed)
        case .connectInPaneChoice:
            callbacks.selectPanePreset(SSHDestination.preset(for: parsed))
        case .connectReplacingPane:
            // The dialog holds the original pane weakly. Passing a missing
            // pane to the replacement path would target the current focus.
            let open = capturedPaneExists ? callbacks.replacePane : callbacks.openNewWindow
            open(SSHDestination.preset(for: parsed))
        case .connectInNewWindow:
            callbacks.openNewWindow(SSHDestination.preset(for: parsed))
        }
        return nil
    }
}

/// Keeps the primary button width stable when toggling Terminal and Files.
struct RemoteConnectSubmitLabel: View {
    let title: String
    let reserveModeTitles: Bool
    let minWidth: CGFloat

    var body: some View {
        if reserveModeTitles {
            ZStack {
                Text(L10n.text("sftp.host.connect")).opacity(0).accessibilityHidden(true)
                Text(L10n.text("ui.connect.action.browseFiles")).opacity(0).accessibilityHidden(true)
                Text(L10n.text("ui.connect.action.connectNewWindow")).opacity(0).accessibilityHidden(true)
                Text(title)
            }
            .frame(minWidth: minWidth)
        } else {
            Text(title).frame(minWidth: minWidth)
        }
    }
}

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
    var target: RemoteConnectTarget = .newWindowOnly

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 8) {
                Toggle(L10n.text("ui.connect.inNewWindow"), isOn: $inNewWindow)
                    .disabled(!target.canReplacePane)
                    .fixedSize()
                    .accessibilityIdentifier("connect-new-window")
                Text(target.summary(inNewWindow: inNewWindow))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(target.summary(inNewWindow: inNewWindow))
                    .accessibilityIdentifier("connect-destination-summary")
            }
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
