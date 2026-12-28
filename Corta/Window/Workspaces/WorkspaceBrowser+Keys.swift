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

/// Consume repeated Return and the matching key-up even after focus moves
/// to a terminal. A fresh press is always a distinct user gesture.
enum WorkspaceKeys {
    private static var monitor: Any?
    private static var heldCodes = Set<UInt16>()

    // periphery:ignore - the workspace switcher reads this for IME-safe keys
    static func handles(_ code: UInt16) -> Bool {
        [36, 76, 53, 125, 126].contains(code)
    }

    /// SwiftUI fields and AppKit search fields both edit through a text
    /// view, but the first responder is not always typed as `NSTextView`.
    static func isComposing(_ responder: NSResponder?) -> Bool {
        if let text = responder as? NSTextView { return text.hasMarkedText() }
        if let client = responder as? NSTextInputClient { return client.hasMarkedText() }
        return (responder as? NSView)?.inputContext?.client.hasMarkedText() == true
    }

    static func consumeUntilRelease(_ event: NSEvent, localMode: Bool = false) {
        guard event.type == .keyDown, localMode || event.keyCode == 36 || event.keyCode == 76 else { return }
        // Saving can outlast the repeat delay, even across application changes.
        // Losing focus doesn't end a press. If the key-up went to another app,
        // the next nonrepeating key-down still clears the guard and passes through.
        heldCodes.insert(event.keyCode)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { next in
            Self.filter(next)
        }
    }

    /// Evaluates one event against currently held keys. Exposed for synthetic
    /// event tests without installing global hooks or grabbing focus.
    @MainActor
    static func filter(_ next: NSEvent) -> NSEvent? {
        guard heldCodes.contains(next.keyCode) else { return next }
        if next.type == .keyDown && next.isARepeat { return nil }
        heldCodes.remove(next.keyCode)
        if heldCodes.isEmpty, let token = monitor {
            NSEvent.removeMonitor(token)
            monitor = nil
        }
        return next.type == .keyUp ? nil : next
    }

    @MainActor
    static func resetHeldKeys() {
        heldCodes.removeAll()
        if let token = monitor {
            NSEvent.removeMonitor(token)
            monitor = nil
        }
    }
}

extension WorkspaceBrowser {
    var composing: Bool { WorkspaceKeys.isComposing(firstResponder) }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil, !composing else { return false }
        let modifiers = event.modifierFlags.intersection([.option, .control, .command, .shift])
        if modifiers == .command {
            return handleCommand(event)
        }
        guard modifiers.isEmpty else { return false }
        if event.keyCode == 53 {
            if !event.isARepeat { escape() }
            return true
        }
        guard selection.detail == nil, let search, let editor = search.currentEditor(),
            firstResponder === editor else { return false }
        switch event.keyCode {
        case 125, 126:
            guard selection.move(event.keyCode == 125 ? 1 : -1) else { return true }
            announce()
        case 36, 76:
            if !event.isARepeat, let row = selection.current {
                WorkspaceKeys.consumeUntilRelease(event)
                perform(.select(row))
            }
        default: return false
        }
        return true
    }

    private func handleCommand(_ event: NSEvent) -> Bool {
        if event.charactersIgnoringModifiers == "w" {
            if !event.isARepeat { dismiss() }
            return true
        }
        if event.charactersIgnoringModifiers == "n", !selection.readOnly {
            if !event.isARepeat { perform(.create) }
            return true
        }
        guard let row = selection.detail ?? selection.current else { return false }
        switch event.charactersIgnoringModifiers {
        case "i": if !event.isARepeat { perform(.inspect(row)) }
        case "r" where !selection.readOnly: if !event.isARepeat { perform(.rename(row)) }
        case "\u{7f}" where !selection.readOnly: if !event.isARepeat { perform(.remove(row)) }
        default: return false
        }
        return true
    }

    private func escape() {
        if selection.detail != nil {
            perform(.back)
        } else if !selection.query.isEmpty {
            search?.stringValue = ""
            (search?.currentEditor() as? NSTextView)?.string = ""
            selection.search("")
        } else {
            dismiss()
        }
    }

    func announce() {
        guard let row = selection.current else { return }
        let label = row.label(unavailable: selection.unavailable.contains(row.id))
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
