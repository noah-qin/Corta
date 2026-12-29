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

/// Keep selection and copying native. When AppKit routes Escape to the
/// preview as a text command, click the same button as the sheet shortcut.
final class PastePreviewTextView: NSTextView {
    weak var cancelButton: NSButton?

    override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText() else { return }
        cancelButton?.performClick(sender)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
            !hasMarkedText()
        {
            cancelOperation(self)
            return
        }
        super.keyDown(with: event)
    }
}

/// A long document can move the clip view while the alert installs its
/// accessory. Position it once, leaving later layouts to the reader.
final class PastePreviewScrollView: NSScrollView {
    private var positioned = false
    private var presented = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !positioned { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard !positioned, window != nil, !contentView.bounds.isEmpty else { return }
        positioned = true
        showFirstLine()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        // The sheet can center its accessory after the initial layout.
        // Correct it at first display only, never during a reader's scroll.
        guard !presented, window != nil, !contentView.bounds.isEmpty else { return }
        presented = true
        showFirstLine()
    }

    private func showFirstLine() {
        guard let preview = documentView as? NSTextView else { return }
        preview.setSelectedRange(NSRange(location: 0, length: 0))
        // Let TextKit resolve the first line before the clip view gets
        // its final origin. A pending scroll to the old selection can
        // otherwise move the viewport again on macOS 26.
        preview.scrollToBeginningOfDocument(nil)
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
    }
}
