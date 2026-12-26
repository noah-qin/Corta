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
    private static var observer: NSObjectProtocol?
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

    private static func cancel() {
        heldCodes.removeAll()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    static func consumeUntilRelease(_ event: NSEvent) {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 else { return }
        // A slow save may outlast the initial repeat delay by several seconds.
        // Track the physical keys independently until release or a fresh press.
        heldCodes.insert(event.keyCode)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { next in
            guard heldCodes.contains(next.keyCode) else { return next }
            if next.type == .keyDown && next.isARepeat { return nil }
            heldCodes.remove(next.keyCode)
            if heldCodes.isEmpty { cancel() }
            return next.type == .keyUp ? nil : next
        }
        // The sheet resigning key is the expected handoff to the terminal.
        // Only leaving the app can lose the matching key-up during that handoff.
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { cancel() }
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
            selection.move(event.keyCode == 125 ? 1 : -1)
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
