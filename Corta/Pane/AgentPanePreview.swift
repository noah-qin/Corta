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

/// A one-transfer choice. Confirmation hands off the exact string shown in the read-only view.
final class AgentPanePreview: NSView {
    private let payload: AgentPanePayload
    private let preview = NSTextView()
    private let withSource = NSButton(radioButtonWithTitle: L10n.text("agent.transfer.source"),
                                      target: nil, action: nil)
    private let bodyOnly = NSButton(radioButtonWithTitle: L10n.text("agent.transfer.body"),
                                    target: nil, action: nil)

    static func present(
        _ payload: AgentPanePayload, to target: String, in window: NSWindow,
        onConfirm: @escaping (String) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = L10n.format("agent.transfer.title", target)
        let accessory = AgentPanePreview(payload)
        alert.accessoryView = accessory
        alert.addButton(withTitle: L10n.text("agent.transfer.add"))
        alert.addButton(withTitle: L10n.text("common.cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { onConfirm(accessory.preview.string) }
        }
    }

    private init(_ payload: AgentPanePayload) {
        self.payload = payload
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: 164))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        preview.frame = scroll.contentView.bounds
        preview.isEditable = false
        preview.isSelectable = false
        preview.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        preview.textContainerInset = NSSize(width: 6, height: 8)
        preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.setAccessibilityIdentifier("agent-transfer-preview")
        scroll.documentView = preview
        addSubview(scroll)

        var left: CGFloat = 0
        for button in [withSource, bodyOnly] {
            button.target = self
            button.action = #selector(selectMode(_:))
            button.sizeToFit()
            button.setFrameOrigin(NSPoint(x: left, y: 174))
            left = button.frame.maxX + 20
            addSubview(button)
        }
        selectMode(withSource)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectMode(_ sender: NSButton) {
        withSource.state = sender === withSource ? .on : .off
        bodyOnly.state = sender === bodyOnly ? .on : .off
        preview.string = sender === withSource ? payload.text : payload.fencedBody
        preview.scrollToBeginningOfDocument(nil)
    }
}
