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

extension WorkspacePaneStart.Kind {
    var workspaceLabel: String {
        switch self {
        case .local: L10n.text("workspace.local")
        case .chooseDirectory: L10n.text("workspace.waitingForFolder")
        case .remote: L10n.text("workspace.remoteKind")
        case .preset: L10n.text("workspace.presetKind")
        }
    }

    var symbol: String {
        switch self {
        case .local: "folder"
        case .chooseDirectory: "folder.badge.questionmark"
        case .remote: "network"
        case .preset: "terminal"
        }
    }
}

extension WorkspaceCapture.Proposal {
    var description: String {
        if kind == .local {
            return directory.map { ($0 as NSString).abbreviatingWithTildeInPath }
                ?? L10n.text("workspace.noDirectory")
        }
        guard let directory else { return kind.workspaceLabel }
        return kind.workspaceLabel + " · " + L10n.text("workspace.fallback") + " "
            + (directory as NSString).abbreviatingWithTildeInPath
    }
}

struct WorkspaceStartRow: View {
    @Binding var row: WorkspaceReview.Row
    let reveal: () -> Void
    let chooseFolder: (WorkspacePaneStart.Kind) -> Void

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: row.current.kind.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(row.current.kind.workspaceLabel)
                Text(verbatim: row.place.label)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(row.place.label)
                if row.pane.focused {
                    Label(L10n.text("workspace.initial"), systemImage: "scope")
                        .labelStyle(.iconOnly).foregroundStyle(Color.accentColor)
                        .help(L10n.text("workspace.initial"))
                        .accessibilityLabel(L10n.text("workspace.initial"))
                }
                Spacer(minLength: 4)
                if row.canUseCurrent, let current = row.current.start {
                    Button(L10n.text("workspace.useCurrent")) { row.select(current) }
                        .buttonStyle(.glass)
                        .tint(.accentColor)
                        .accessibilityLabel(L10n.text("workspace.useCurrent") + " · " + row.place.label)
                        .accessibilityIdentifier("workspace.useCurrent")
                }
                choices
            }
            if !changes.isEmpty {
                Text(verbatim: changes)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(row.needsConfirmation ? Color.accentColor : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if row.moved, let old = row.previous, old.place.label != row.place.label {
                Text(verbatim: old.place.label + " → " + row.place.label).font(.caption).foregroundStyle(.secondary)
            }
            if row.updating, row.saved == nil, row.current.kind == .local,
               let path = row.current.directory, row.choice == nil || row.choice == row.current.start {
                DisclosureGroup(isExpanded: $expanded) {
                    Text(verbatim: path).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text(verbatim: L10n.text(row.choice == nil ? "workspace.current" : "workspace.next")
                         + "  " + WorkspacePathLabel.short(path))
                        .font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(path).accessibilityLabel(path)
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    if let saved = row.saved, saved != row.choice {
                        target("workspace.before", WorkspaceCapture.Proposal(saved))
                    }
                    if showsCurrent {
                        target("workspace.current", row.current)
                    }
                    if let choice = row.choice {
                        let same = row.updating && choice == row.saved
                        target(row.updating ? "workspace.next" : "workspace.startAt",
                               WorkspaceCapture.Proposal(choice), kept: same)
                    }
                }
                .font(.callout)
            }
            if row.unavailable != nil || row.keepOffline {
                Label(L10n.text("workspace.offline"), systemImage: "externaldrive.badge.questionmark")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
            if row.current.kind.isManual || row.choice?.kind.isManual == true {
                Text(L10n.text("workspace.manualPrivacy"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
        .background(row.needsConfirmation ? Color.accentColor.opacity(0.09) : .clear,
                    in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
        .accessibilityIdentifier("workspace.startRow")
    }

    private var accessibilityName: String {
        var parts = [row.place.label]
        if row.pane.focused { parts.append(L10n.text("workspace.initial")) }
        if row.needsConfirmation && row.updating { parts.append(L10n.text("workspace.required")) }
        if !changes.isEmpty { parts.append(changes) }
        return parts.joined(separator: ", ")
    }

    private var showsCurrent: Bool {
        row.choice != row.current.start || row.choice == nil
    }

    private var changes: String {
        var values = [String]()
        if row.needsConfirmation && !row.updating { values.append(L10n.text("workspace.required")) }
        if row.pane.imported {
            values.append(L10n.text("workspace.importedPane"))
        } else if row.updating && row.saved == nil {
            values.append(L10n.text("workspace.addedPane"))
        }
        if row.typeChanged {
            values.append(L10n.text(row.pane.localOverride ? "workspace.once" : "workspace.changedType"))
        }
        if row.directoryChanged { values.append(L10n.text("workspace.changedFolder")) }
        if row.moved { values.append(L10n.text("workspace.moved")) }
        if row.focusedDifferently { values.append(L10n.text("workspace.changedFocus")) }
        return values.joined(separator: " · ")
    }

    private func target(_ key: String, _ value: WorkspaceCapture.Proposal, kept: Bool = false) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(verbatim: kept ? L10n.text("workspace.before") + " · " + L10n.text(key) : L10n.text(key))
                .foregroundStyle(.secondary)
            Text(verbatim: value.description)
                .font(value.kind == .local ? .system(.callout, design: .monospaced) : .callout)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .help(value.directory ?? value.description)
                .accessibilityLabel(value.kind == .local ? value.directory ?? value.description : value.description)
        }
        .accessibilityElement(children: .combine)
    }

    private var choices: some View {
        WorkspaceStartMenu(row: $row, reveal: reveal, chooseFolder: chooseFolder).fixedSize()
    }
}

/// A native pull-down keeps a real key view and a distinct accessible
/// name for each pane, even with Keyboard Navigation turned off.
private struct WorkspaceStartMenu: NSViewRepresentable {
    @Binding var row: WorkspaceReview.Row
    let reveal: () -> Void
    let chooseFolder: (WorkspacePaneStart.Kind) -> Void

    struct MenuKey: Equatable {
        let id: UUID
        let placeLabel: String
        let needsConfirmation: Bool
        let canUseCurrent: Bool
        let saved: WorkspacePaneStart?
        let retainable: WorkspacePaneStart?
        let unavailable: String?
        let keepOffline: Bool
        let current: WorkspaceCapture.Proposal
        let manualKind: WorkspacePaneStart.Kind?
        let isEnabled: Bool
    }

    final class Button: NSPopUpButton {
        var reveal: (() -> Void)?
        var lastMenuKey: MenuKey?
        private var actions: [() -> Void] = []

        override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            // AppKit can move focus while SwiftUI is updating the row.
            // Wait for layout before scrolling its paths into view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.canBecomeKeyView, let window = self.window,
                    window.firstResponder === self, window.sheetParent != nil else { return }
                self.reveal?()
            }
            return true
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 49, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) {
                if !event.isARepeat { performClick(nil) }
                return
            }
            super.keyDown(with: event)
        }

        func reset(symbol: String, compact: Bool) {
            actions.removeAll()
            let menu = NSMenu()
            menu.autoenablesItems = false
            let header = NSMenuItem(title: compact ? "" : L10n.text("workspace.choose"), action: nil, keyEquivalent: "")
            header.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(header)
            self.menu = menu
        }

        func append(_ title: String, run: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(performChoice(_:)), keyEquivalent: "")
            item.tag = actions.count
            item.target = self
            actions.append(run)
            menu?.addItem(item)
        }

        @objc private func performChoice(_ item: NSMenuItem) {
            guard isEnabled, item.menu === menu, actions.indices.contains(item.tag) else { return }
            actions[item.tag]()
        }
    }

    func makeNSView(context: Context) -> Button {
        let button = Button(frame: .zero, pullsDown: true)
        button.bezelStyle = .glass
        button.imagePosition = .imageLeading
        // AppKit exposes the cell as the menu button to VoiceOver.
        button.cell?.setAccessibilityIdentifier("workspace.chooseStart")
        return button
    }

    func updateNSView(_ button: Button, context: Context) {
        button.reveal = reveal
        let enabled = context.environment.isEnabled
        let key = MenuKey(
            id: row.id, placeLabel: row.place.label, needsConfirmation: row.needsConfirmation,
            canUseCurrent: row.canUseCurrent, saved: row.saved, retainable: row.retainable,
            unavailable: row.unavailable, keepOffline: row.keepOffline, current: row.current,
            manualKind: manualKind, isEnabled: enabled)
        guard button.lastMenuKey != key else { return }
        button.lastMenuKey = key
        button.isBordered = row.needsConfirmation
        button.contentTintColor = row.needsConfirmation ? .controlAccentColor : nil
        button.isEnabled = enabled
        let symbol = row.needsConfirmation ? "exclamationmark.circle" : "pencil"
        button.reset(symbol: row.canUseCurrent ? "ellipsis" : symbol, compact: row.canUseCurrent)
        button.toolTip = L10n.text("workspace.choose")
        button.cell?.setAccessibilityLabel(L10n.text("workspace.choose") + " · " + row.place.label)
        if let saved = row.saved {
            button.append(L10n.text("workspace.keep")) { row.select(saved) }
        }
        if let known = row.retainable, known.directory != nil,
            row.unavailable == known.directory || row.keepOffline {
            button.append(L10n.text("workspace.keepOffline")) { row.select(known, offline: true) }
        }
        if let current = row.current.start {
            let title = current.kind == .local ? L10n.text("workspace.useCurrent")
                : L10n.format("workspace.confirmType", current.kind.workspaceLabel)
            button.append(title) { row.select(current) }
        }
        if !row.current.kind.isManual || row.saved?.kind.isManual == false {
            if button.numberOfItems > 1 { button.menu?.addItem(.separator()) }
            button.append(L10n.text("workspace.chooseFolder")) { chooseFolder(.local) }
            button.append(L10n.text("workspace.home")) { row.select(.localDirectory(NSHomeDirectory())) }
        }
        if let kind = manualKind {
            if button.numberOfItems > 1 { button.menu?.addItem(.separator()) }
            button.append(L10n.text("workspace.chooseFallback")) { chooseFolder(kind) }
            button.append(L10n.text("workspace.noFallback")) {
                row.select(kind == .remote
                           ? .manualRemote(fallbackDirectory: nil) : .manualPreset(fallbackDirectory: nil))
            }
        }
    }

    private var manualKind: WorkspacePaneStart.Kind? {
        if row.current.kind.isManual { return row.current.kind }
        if let saved = row.saved?.kind, saved.isManual { return saved }
        return nil
    }
}
