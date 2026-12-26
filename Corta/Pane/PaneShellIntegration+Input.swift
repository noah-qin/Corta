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

extension PaneShellIntegration {
    // MARK: - OSC 52

    /// Puts OSC 52 text on the pasteboard if the user allows it. Called per
    /// output batch from the damage pass; the policy lives here because the
    /// core has no pasteboard and no user.
    /// Every queued write, oldest first, each answered on its own.
    func drainClipboardRequests() {
        while let request = session.takeClipboardCopyRequest() {
            applyClipboardRequest(request)
        }
    }

    func drainClipboardRequests(_ requests: [ClipboardCopyRequest]) {
        for request in requests {
            applyClipboardRequest(request)
        }
    }

    private func applyClipboardRequest(_ request: ClipboardCopyRequest) {
        guard let host, let session = host.session else { return }
        guard !host.isPrivate, ConfigurationStore.shared.configuration.allowClipboardWrite else {
            if !request.refusal.isEmpty { session.write(request.refusal) }
            return
        }
        let pasteboard = AppPasteboard.clipboard
        pasteboard.clearContents()
        let reply = pasteboard.setString(request.text, forType: .string) ? request.acknowledgement : request.failure
        if !reply.isEmpty { session.write(reply) }
    }

    // MARK: - Status marks and directory completion

    func handleDirectoryCompletionKey(_ event: NSEvent) -> Bool {
        if let terminalView, terminalView.shellOverlay.historySuggestion != nil {
            let overlay = terminalView.shellOverlay
            let eligible = ConfigurationStore.shared.configuration.historySuggestions && isFocusedPane
                && scrollOffset == 0 && host?.search.bar == nil && !session.isCommandRunning
                && !session.isAlternateScreenActive && !terminalView.hasMarkedText()
            let sequence = eligible ? ShellOverlayView.historyKeySequence(for: event) : nil
            overlay.hideCompletion()
            guard let sequence else { return false }
            session.write(Array(sequence.utf8))
            return true
        }
        guard let terminalView, let state = terminalView.shellOverlay.completion,
            !state.candidates.isEmpty else { return false }
        guard ConfigurationStore.shared.configuration.directoryCompletion,
            isFocusedPane, !session.isCommandRunning, !session.isAlternateScreenActive,
            event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
            !terminalView.hasMarkedText() else {
            terminalView.shellOverlay.hideCompletion()
            return false
        }
        switch event.keyCode {
        case 48 where !event.modifierFlags.contains(.shift): // Tab only fills; Shift+Tab stays with the shell.
            acceptDirectoryCompletion(index: state.selectedIndex)
            return true
        case 123, 124:
            // Only horizontal arrows select; up/down retain shell history navigation.
            let next = event.keyCode == 124
            session.write(Array((next ? "\u{1b}[98~" : "\u{1b}[97~").utf8))
            return true
        case 53:
            session.write(Array("\u{1b}[96~".utf8))
            terminalView.shellOverlay.hideCompletion()
            return true
        default:
            terminalView.shellOverlay.hideCompletion()
            return false
        }
    }

    func acceptDirectoryCompletion(index: Int) {
        guard let terminalView, let state = terminalView.shellOverlay.completion,
            state.candidates.indices.contains(index), !session.isCommandRunning,
            isFocusedPane, !session.isAlternateScreenActive else { return }
        // Only fixed widget sequences, never bytes originating from PTY output.
        let delta = index - state.selectedIndex
        let movement = delta < 0 ? "\u{1b}[97~" : "\u{1b}[98~"
        session.write(Array((String(repeating: movement, count: abs(delta)) + "\u{1b}[99~").utf8))
        terminalView.shellOverlay.hideCompletion()
        terminalView.window?.makeFirstResponder(terminalView)
    }
}
