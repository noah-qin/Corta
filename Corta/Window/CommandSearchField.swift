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

/// Leave marked text and its candidate selection to the field editor.
struct CommandSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let size: CGFloat
    var showsSearchButton = true
    var focusOnOpen = true
    var move: ((Int) -> Void)?
    var submit: (() -> Void)?
    var cancel: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.font = .systemFont(ofSize: size)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.sendsSearchStringImmediately = true
        // VoiceOver can land on the editable cell inside the hosting view.
        field.setAccessibilityLabel(prompt)
        if let cell = field.cell as? NSSearchFieldCell {
            cell.setAccessibilityLabel(prompt)
            if !showsSearchButton { cell.searchButtonCell = nil }
        }
        field.delegate = context.coordinator
        if focusOnOpen {
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                field.window?.makeFirstResponder(field)
            }
        }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        coordinator.synchronize(field)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var owner: CommandSearchField
        var pendingExternal: String?
        var committed: String
        init(_ owner: CommandSearchField) {
            self.owner = owner
            committed = owner.text
        }

        func synchronize(_ field: NSSearchField) {
            let value = owner.text
            if WorkspaceKeys.isComposing(field.currentEditor()) {
                // A second reset may have restored the original query while
                // the IME was still open. Only the latest value may win.
                pendingExternal = committed == value ? nil : value
                return
            }
            pendingExternal = nil
            committed = value
            if field.stringValue != value { field.stringValue = value }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField, !WorkspaceKeys.isComposing(field.currentEditor()) else {
                return
            }
            if let pendingExternal {
                self.pendingExternal = nil
                field.stringValue = pendingExternal
            }
            committed = field.stringValue
            if owner.text != committed { owner.text = committed }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            if pendingExternal != nil { controlTextDidChange(note) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): owner.move?(-1); return owner.move != nil
            case #selector(NSResponder.moveDown(_:)): owner.move?(1); return owner.move != nil
            case #selector(NSResponder.cancelOperation(_:)): owner.cancel?(); return owner.cancel != nil
            case #selector(NSResponder.insertNewline(_:)):
                guard let submit = owner.submit else { return false }
                if let event = NSApp.currentEvent, event.type == .keyDown {
                    guard !event.isARepeat else { return true }
                    WorkspaceKeys.consumeUntilRelease(event)
                }
                submit()
                return true
            default: return false
            }
        }
    }
}
