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

/// Typing searches; Return steps to the next match and Esc closes the bar.
extension PaneSearch: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        guard (notification.object as? NSTextField) === field else { return }
        // Marked text is the input method's preedit, not the query: composing
        // 状态 with Pinyin must not search for z, zh, zhuang or scroll the
        // viewport to each. The change that replaces it with the committed
        // text sweeps the scrollback once.
        guard !isComposingText else {
            if task != nil || pacingWake != nil { cancelPendingSearch() }
            return
        }
        updateResults(scrollsToMatch: true)
    }

    /// Return is next match; Esc (sent as `cancelOperation:`) closes the bar.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
        -> Bool
    {
        // Field-editor commands can also arrive outside the Escape monitor.
        guard control === field, !textView.hasMarkedText() else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            showNextMatch()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            close()
            return true
        }
        return false
    }
}
