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
import CortaTerminal

extension TerminalPaneViewController {
    @objc func toggleKeyboardCopy(_: Any?) { keyboardCopy.toggle() }
}

/// Explicit mode, with a persistent cue. The host owns it so closing,
/// restarting or resizing cannot transfer pending keys to a new session.
final class PaneKeyboardCopy {
    private weak var pane: TerminalPaneViewController?
    private weak var session: TerminalSession?
    private var cursor: KeyboardCopyCursor?
    private var original: (selection: TerminalSelection, content: SelectionContent)?
    private var active: TerminalSelection?
    private var badge: CopyModeBadge?

    init(_ pane: TerminalPaneViewController) { self.pane = pane }

    var isActive: Bool { cursor != nil }

    func toggle() {
        if isActive { finish(); return }
        guard let pane, pane.isOperable, !pane.didTeardown, let session = pane.session,
              let view = pane.terminalView, !view.hasMarkedText(),
              pane.sessionEndedPanel == nil, !pane.composer.isOpen
        else { return }
        pane.search.close()
        guard let window = view.window, window.makeFirstResponder(view) else { return }
        let grid = session.snapshot()
        pane.pointer.dropSelectionIfRewritten(in: grid)
        self.session = session
        original = pane.pointer.selectionContent
        let start = KeyboardCopyCursor(grid: grid, scrollOffset: pane.scrollOffset)
        badge = CopyModeBadge(over: view)
        view.activeCopyMode = self
        show(start, in: grid, on: pane)
        view.announceFeedback(L10n.text("keyboardCopy.help"))
    }

    /// Exit without restoring coordinates when the source is about to change.
    func discard() {
        guard isActive else { return }
        pane?.terminalView?.activeCopyMode = nil
        cursor = nil
        active = nil
        original = nil
        session = nil
        badge?.removeFromSuperview()
        badge = nil
    }

    private func finish() {
        defer { discard() }
        guard let pane, let session, pane.session === session, let cursor else { return }
        let grid = session.snapshot()
        pane.scrollOffset = cursor.restoredOffset(in: grid)
        pane.scrollAnchorTotalPushed = pane.scrollOffset > 0 ? grid.scrollback.totalPushed : nil
        if let original, Selection.isUnchanged(original.content, in: grid) {
            pane.pointer.setSelection(pane.pointer.selectionRange(for: original.selection, in: grid), in: grid)
        } else {
            pane.pointer.clearSelection()
        }
    }

    private func show(_ cursor: KeyboardCopyCursor, in grid: Grid, on pane: TerminalPaneViewController) {
        self.cursor = cursor
        let offset = cursor.visibleOffset(from: pane.scrollOffset, in: grid)
        pane.scrollOffset = offset
        pane.scrollAnchorTotalPushed = offset > 0 ? grid.scrollback.totalPushed : nil
        pane.pointer.setSelection(cursor.selection(in: grid), in: grid)
        active = pane.selection
        badge?.setAtTop(cursor.head.row + offset > grid.rows / 2)
    }

    /// Every key in the mode is local, including invalid or stale gestures.
    func handle(_ event: NSEvent) -> Bool {
        guard var cursor else { return false }
        guard let pane, let session, pane.session === session, !pane.didTeardown else {
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            discard()
            return true
        }
        let key = Self.key(event)
        if key == "escape" || key == "q" {
            guard !event.isARepeat else { return true }
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            finish()
            return true
        }
        let (grid, records) = session.snapshotWithCommands()
        pane.pointer.dropSelectionIfRewritten(in: grid)
        guard let active, active == pane.selection, cursor.reanchor(in: grid) else {
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            finish()
            pane.terminalView?.showToast(L10n.text("keyboardCopy.changed"), kind: .warning)
            return true
        }
        if key == "y" || key == "return" {
            guard !event.isARepeat else { return true }
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            pane.commands.copySelection(source: .manual)
            finish()
            return true
        }
        apply(key, repeating: event.isARepeat, cursor: &cursor, grid: grid, records: records)
        show(cursor, in: grid, on: pane)
        return true
    }

    private func apply(
        _ key: String, repeating: Bool, cursor: inout KeyboardCopyCursor, grid: Grid, records: CommandRecordStore
    ) {
        if let move = Self.moves[key] {
            cursor.move(move, in: grid)
        } else if let pick = Self.commands[key] {
            cursor.pickCommand(pick, in: grid, records: records.recordsInOrder)
        } else if let shape = Self.shapes[key] {
            if !repeating { cursor.toggle(shape) }
        } else if key == "t" {
            cursor.pickToken(in: grid)
        }
    }

    private static let moves: [String: KeyboardCopyCursor.Move] = [
        "h": .left, "j": .down, "k": .up, "l": .right, "0": .lineStart, "$": .lineEnd,
        "g": .first, "G": .last, "w": .nextWord, "b": .previousWord,
        "pageUp": .pageUp, "pageDown": .pageDown,
    ]

    private static let shapes: [String: KeyboardCopyCursor.Shape] = [
        "v": .character, " ": .character, "V": .line, "rectangle": .rectangle,
    ]

    private static let commands: [String: KeyboardCopyCursor.Command] = [
        "[": .previous, "]": .next, "o": .current,
    ]

    static func key(_ event: NSEvent) -> String {
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        let text = event.charactersIgnoringModifiers ?? ""
        if modifiers == .control && text == "v" { return "rectangle" }
        guard modifiers.isSubset(of: .shift) else { return "" }
        switch event.keyCode {
        case 53: return "escape"
        case 36, 76: return "return"
        case 123: return "h"
        case 124: return "l"
        case 125: return "j"
        case 126: return "k"
        case 115: return "0"
        case 119: return "$"
        case 116: return "pageUp"
        case 121: return "pageDown"
        default: return text
        }
    }
}

private final class CopyModeBadge: NSVisualEffectView {
    private var top: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!

    init(over view: TerminalView) {
        super.init(frame: .zero)
        material = .hudWindow
        state = .active
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = CortaDesign.Radius.control
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: L10n.text("keyboardCopy.help"))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        view.addSubview(self)
        top = topAnchor.constraint(equalTo: view.topAnchor, constant: 8)
        bottom = bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: view.centerXAnchor),
            widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setAtTop(_ atTop: Bool) {
        let pin = atTop ? top : bottom
        guard pin?.isActive != true else { return }
        (atTop ? bottom : top)?.isActive = false
        pin?.isActive = true
    }
}
