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
