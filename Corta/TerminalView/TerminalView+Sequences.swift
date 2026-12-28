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

extension TerminalView {
    func sendsMeta(for event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        guard flags.contains(.option) else { return false }
        return optionBehavior?(flags) ?? optionAsMeta?() ?? false
    }

    /// Prefixes arrive through AppKit before the menu. A plain suffix can
    /// also reach keyDown directly, so both paths use the same per-view state.
    func handleSequence(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, pendingSequence.isWaiting || event.modifierFlags.contains(.command) else {
            return false
        }
        guard let bindings = keybindings?(), !bindings.sequences.isEmpty,
            activeCopyMode == nil, !hasMarkedText(), let text = Shortcut.eventKey(event)
        else {
            pendingSequence = .init()
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = Shortcut(text, flags)
        switch pendingSequence.advance(key, at: event.timestamp, bindings: bindings, repeating: event.isARepeat) {
        case .pass: return false
        case .consume:
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            return true
        case .waiting:
            // Fixed application shortcuts always take precedence over a prefix.
            guard !AppDelegate.hasFixedMenuShortcut(key) else { pendingSequence = .init(); return false }
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            return true
        case .run(let command):
            guard !AppDelegate.hasFixedMenuShortcut(key) else { return false }
            WorkspaceKeys.consumeUntilRelease(event, localMode: true)
            let item = NSMenuItem(title: command.title, action: command.action, keyEquivalent: "")
            if let tag = command.menuTag { item.tag = tag }
            guard command.isOfferedInPalette, CommandPaletteController.isAvailable(command.action, in: window),
                NSApp.sendAction(command.action, to: nil, from: item)
            else { NSSound.beep(); return true }
            return true
        }
    }
}
