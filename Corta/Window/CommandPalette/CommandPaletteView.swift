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
import Foundation

/// The command palette, in SwiftUI, glass included.
/// `CommandPaletteModel` owns the state; `CommandPaletteController` only
/// hosts this view as its transparent panel's content and forwards
/// `show(_:)`.
///
/// Glass for floating chrome, like the search bar; one surface, so one
/// `GlassEffectContainer`. Reduce Transparency and Increase Contrast are
/// environment values: an opaque tint and a drawn border.
///
/// The search field keeps focus the whole time the palette is open — arrow
/// keys, Return and Escape are all read off it directly (`.onKeyPress`/
/// `.onExitCommand`) rather than through a table view's own selection, so
/// no local key-event monitor is needed: a text field never consumes
/// vertical arrow keys, and intercepting them at the field is enough.
struct CommandPaletteView: View {
    /// The panel's content size; the controller creates the panel from it.
    static let size = CGSize(width: 520, height: 360)

    @Bindable var model: CommandPaletteModel
    @FocusState private var searchFocused: Bool
    /// Nil: the system's settings (`GlassAccessibility`).
    var accessibilityOverride: GlassAccessibility?
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.colorSchemeContrast) private var systemContrast

    private var accessibility: GlassAccessibility {
        accessibilityOverride ?? GlassAccessibility(
            reduceTransparency: systemReduceTransparency,
            increaseContrast: systemContrast == .increased)
    }
    private var reduceTransparency: Bool { accessibility.reduceTransparency }

    /// Rounded as the connect sheet's glass cards are, not a pill: a panel
    /// reads as a window.
    private static let shape = RoundedRectangle(cornerRadius: CortaDesign.Radius.panel, style: .continuous)

    var body: some View {
        GlassEffectContainer {
            content
                .cortaGlass(in: Self.shape, opaque: reduceTransparency)
                .overlay {
                    // An opaque panel has no material edge.
                    if let border = accessibility.panelBorder {
                        Self.shape.strokeBorder(Color(nsColor: border), lineWidth: 1)
                    }
                }
        }
    }

    private var composing: Bool { WorkspaceKeys.isComposing(NSApp.keyWindow?.firstResponder) }

    // The editor keeps keyboard focus, so changing the visual selection alone
    // does not tell VoiceOver which result Return will run. Only announce
    // explicit navigation, never a refresh, a boundary key or a partial query.
    func moveSelection(by delta: Int, announce: (String) -> Void = { name in
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: name, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }) {
        let previous = model.selectedRowID
        model.moveSelection(by: delta)
        guard let id = model.selectedRowID, id != previous,
              let row = model.rows.first(where: { $0.id == id && $0.selectable }) else { return }
        announce(row.accessibleName(unavailable: model.unavailable))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(L10n.text("commandPalette.placeholder"), text: $model.query)
                    .accessibilityLabel(L10n.text("commandPalette.placeholder"))
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($searchFocused)
                    .onKeyPress(.upArrow) {
                        if composing { return .ignored }
                        moveSelection(by: -1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        if composing { return .ignored }
                        moveSelection(by: 1)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        if composing { return .ignored }
                        if let event = NSApp.currentEvent, event.type == .keyDown {
                            if event.isARepeat { return .handled }
                            WorkspaceKeys.consumeUntilRelease(event)
                        }
                        model.runSelected()
                        return .handled
                    }
                    .onExitCommand { if !composing { model.dismiss() } }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            Divider().padding(.horizontal, 4)
            if model.rows.isEmpty {
                Text(L10n.text("commandPalette.empty"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(model.rows) { row in
                                let isSelected = row.id == model.selectedRowID
                                VStack(alignment: .leading, spacing: 4) {
                                    let content = CommandPaletteRowView(
                                        row: row, isSelected: isSelected, unavailable: model.unavailable)
                                    if case .header = row {
                                        content.accessibilityAddTraits(.isHeader)
                                    } else {
                                        content
                                            .onTapGesture { model.run(row) }
                                            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                                            .accessibilityAction { model.run(row) }
                                            .disabled(!row.selectable)
                                    }
                                    if isSelected, !model.agentPreview.isEmpty {
                                        AgentScreenPreviewView(lines: model.agentPreview)
                                    }
                                }
                                .id(row.id)
                            }
                        }
                    }
                    // Only far enough to show the row: centring scrolled the list on
                    // every arrow press, even with the row already in view.
                    .onChange(of: model.selectedRowID) { _, newValue in
                        guard let newValue else { return }
                        proxy.scrollTo(newValue)
                    }
                    .onChange(of: model.agentPreview.isEmpty) { _, isEmpty in
                        guard !isEmpty, let id = model.selectedRowID else { return }
                        proxy.scrollTo(id)
                    }
                }
            }
        }
        .padding(14)
        // The panel's size is `CommandPaletteView.size`, title bar strip
        // included: the view fills whatever the panel is.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { searchFocused = true }
    }
}

private struct AgentScreenPreviewView: View {
    let lines: [String]

    var body: some View {
        let screenText = lines.joined(separator: "\n")
        let shape = RoundedRectangle(cornerRadius: CortaDesign.Radius.control)
        Text(verbatim: screenText)
            .font(.system(size: 11, design: .monospaced))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.background.opacity(0.55), in: shape)
            .overlay { shape.strokeBorder(.secondary.opacity(0.35)) }
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("agent.screenText") + "\n" + screenText)
            .accessibilityIdentifier("agent-screen-preview")
    }
}

extension Shortcut {
    // VoiceOver can skip the modifier glyphs in plain text. Use the Mac key
    // names for speech and leave the visual shortcut exactly as configured.
    static func spokenName(forDisplayText text: String) -> String {
        var tail = text[...]
        var keys = [String]()
        while let symbol = tail.first, let name = modifierNames[symbol] {
            keys.append(name)
            tail.removeFirst()
        }
        if !tail.isEmpty { keys.append(keyNames[String(tail)] ?? String(tail)) }
        return keys.joined(separator: " ")
    }

    private static let modifierNames: [Character: String] = [
        "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command",
    ]

    private static let keyNames = [
        "↖": "Home", "↘": "End", "⇞": "Page Up", "⇟": "Page Down", "⏎": "Return",
        "⇥": "Tab", "⎋": "Escape", "⌫": "Delete",
        "↑": L10n.text("commandPalette.key.up"),
        "↓": L10n.text("commandPalette.key.down"),
        "←": L10n.text("commandPalette.key.left"),
        "→": L10n.text("commandPalette.key.right"),
        "␣": L10n.text("commandPalette.key.space"),
        ",": L10n.text("commandPalette.key.comma"),
        "[": L10n.text("commandPalette.key.openBracket"),
        "]": L10n.text("commandPalette.key.closeBracket"),
        ".": L10n.text("commandPalette.key.period"),
        "/": L10n.text("commandPalette.key.slash"),
        "+": L10n.text("commandPalette.key.plus"),
        "-": L10n.text("commandPalette.key.minus"),
        "=": L10n.text("commandPalette.key.equals"),
    ]
}

private extension CommandPaletteModel.Row {
    @MainActor
    func accessibleName(unavailable: Set<UUID>) -> String {
        switch self {
        case .header(let title): title
        case .workspace(let item): item.label(unavailable: unavailable.contains(item.id) && item.action == .open)
        case .agent(let entry): entry.title
        case .paneMoveTarget(let target): L10n.text("menu.movePaneToTab") + ": " + target.title
        case .agentPaneTarget(let target): target.title
        case .command(let command, _, let shortcut, _):
            shortcut.isEmpty ? command.title : "\(command.title), \(Shortcut.spokenName(forDisplayText: shortcut))"
        }
    }
}

private struct CommandPaletteRowView: View {
    let row: CommandPaletteModel.Row
    let isSelected: Bool
    var unavailable = Set<UUID>()

    static let rowShape = RoundedRectangle(cornerRadius: CortaDesign.Radius.control, style: .continuous)

    /// The accent, softly, as the connect sheet marks its picked row.
    static func highlight(_ isSelected: Bool) -> AnyShapeStyle {
        isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(.clear)
    }

    var body: some View {
        switch row {
        case .header(let title):
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .padding(.horizontal, 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibleName(unavailable: unavailable))
        case .workspace(let item):
            let missing = unavailable.contains(item.id) && item.action == .open
            HStack {
                Image(systemName: item.action.isLive ? "macwindow" : "square.grid.2x2")
                Text(verbatim: item.record.name).fontWeight(.medium)
                if missing {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).help(L10n.text("workspace.checkFolder"))
                }
                Text(verbatim: item.subtitle).foregroundStyle(.secondary).truncationMode(.middle)
                Spacer()
                Text(verbatim: item.action.title).foregroundStyle(.secondary).layoutPriority(1)
            }
            .font(.system(size: 13)).lineLimit(1)
            .padding(.vertical, 7).padding(.horizontal, 10)
            .background(Self.highlight(isSelected), in: Self.rowShape)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibleName(unavailable: unavailable))
            .accessibilityIdentifier("workspace-palette-" + item.id.uuidString)
            .accessibilityAddTraits(.isButton)
        case .agent(let entry):
            Text(entry.title).font(.system(size: 13))
                .padding(.vertical, 7).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.highlight(isSelected), in: Self.rowShape)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibleName(unavailable: unavailable))
                .accessibilityIdentifier("agent-row-" + entry.id.uuidString)
                .accessibilityAddTraits(.isButton)
        case .paneMoveTarget(let target):
            Text(target.title).font(.system(size: 13))
                .padding(.vertical, 7).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.highlight(isSelected), in: Self.rowShape)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibleName(unavailable: unavailable))
                .accessibilityAddTraits(.isButton)
        case .agentPaneTarget(let target):
            Text(target.title).font(.system(size: 13))
                .padding(.vertical, 7).padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Self.highlight(isSelected), in: Self.rowShape)
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibleName(unavailable: unavailable))
                .accessibilityIdentifier("agent-pane-target-" + target.id.uuidString)
                .accessibilityAddTraits(.isButton)
        case .command(let command, _, let shortcut, _):
            HStack {
                Text(command.title).font(.system(size: 13))
                Spacer()
                // The system font, not a monospaced one: these are the same
                // ⌘⇧D / ← / ⇞ glyphs the menu bar draws, and the menu bar
                // draws them in the system face.
                Text(shortcut).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .foregroundStyle(row.selectable ? .primary : .tertiary)
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(Self.highlight(isSelected), in: Self.rowShape)
            .contentShape(Rectangle())
            // One element with one name, so VoiceOver announces "Split Pane
            // Right, Command Shift D" instead of two adjacent labels.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibleName(unavailable: unavailable))
        }
    }
}
