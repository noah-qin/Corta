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

/// A single button even when the name is visible. Its width changes only
/// within the titlebar. It never asks the content view for any space.
final class WorkspaceButton: NSButton {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private lazy var width = widthAnchor.constraint(equalToConstant: TitlebarButton.side)
    private var hovering = false {
        didSet { updateTint() }
    }
    private(set) var fullName: String?
    private var cachedLabelWidth: CGFloat = 0
    var isCompact: Bool { label.isHidden }

    init(target: AnyObject, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: TitlebarButton.side, height: TitlebarButton.side))
        title = ""
        isBordered = false
        self.target = target
        self.action = action
        setAccessibilityIdentifier("workspace.switch")
        icon.image = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .secondaryLabelColor
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        for view in [icon, label, chevron] as [NSView] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([width, heightAnchor.constraint(equalToConstant: TitlebarButton.side)])
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(name: String?, hasRecords: Bool = true, windowWidth: CGFloat, badge: Bool) {
        var changed = false
        let description: String
        if let name {
            description = L10n.format("workspace.toolbarName", name)
        } else if hasRecords {
            description = L10n.text("workspace.toolbarLabel")
        } else {
            description = L10n.text("workspace.group")
        }
        if name != fullName || toolTip != description {
            toolTip = description
            setAccessibilityLabel(description)
            fullName = name
            label.stringValue = name ?? ""
            cachedLabelWidth = name == nil ? 0 : ceil(label.intrinsicContentSize.width)
            changed = true
        }
        // Leave room for the traffic lights, at least 160 pt of tabs,
        // Connect, New Tab, the secure-input lock and system group margins.
        let limit = min(166, windowWidth - 425 - (badge ? 62 : 0))
        let compact = name == nil || limit < 78
        let targetWidth = compact ? TitlebarButton.side : min(limit, cachedLabelWidth + 54)
        if label.isHidden != compact {
            label.isHidden = compact
            chevron.isHidden = compact
            changed = true
        }
        if width.constant != targetWidth {
            width.constant = targetWidth
            changed = true
        }
        if changed {
            needsLayout = true
            updateTint()
        }
    }

    override func layout() {
        super.layout()
        let start = max(0, (bounds.width - width.constant) * 0.5).rounded()
        let center = bounds.midY.rounded()
        icon.frame = NSRect(x: start + 5, y: center - 9, width: 18, height: 18)
        if !isCompact {
            let height = ceil(label.intrinsicContentSize.height)
            label.frame = NSRect(x: start + 28, y: center - floor(height / 2),
                                 width: max(1, width.constant - 49), height: height)
            chevron.frame = NSRect(x: start + width.constant - 17, y: center - 6, width: 12, height: 12)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    private func updateTint() {
        icon.contentTintColor = hovering || !isCompact ? .labelColor : .secondaryLabelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.07).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        }
    }
}

extension TerminalWindowController {
    func makeWorkspaceItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .cortaWorkspace)
        item.label = L10n.text("workspace.group")
        item.paletteLabel = item.label
        let button = WorkspaceButton(target: self, action: #selector(browseFromToolbar(_:)))
        item.isBordered = false
        item.visibilityPriority = .high
        item.view = button
        workspaceButton = button
        resizeWorkspaceButton()
        return item
    }

    func updateWorkspaceToolbar(hasRecords: Bool) {
        hasWorkspaceRecords = hasRecords
        guard let toolbar = window?.toolbar else { return }
        if !toolbar.items.contains(where: { $0.itemIdentifier == .cortaWorkspace }),
            let before = toolbar.items.firstIndex(where: { $0.itemIdentifier == .cortaConnect }) {
            toolbar.insertItem(withItemIdentifier: .cortaWorkspace, at: before)
        }
        resizeWorkspaceButton()
        selectedTab?.split.applyWindowTitle()
    }

    func resizeWorkspaceButton() {
        guard let window, let workspaceButton else { return }
        let badge = window.toolbar?.items.contains { $0.itemIdentifier == .cortaInputSource } == true
        workspaceButton.update(
            name: workspaceName, hasRecords: hasWorkspaceRecords, windowWidth: window.frame.width, badge: badge)
    }

    func windowDidResize(_ notification: Notification) { resizeWorkspaceButton() }

    @objc private func browseFromToolbar(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.browseWorkspaces(over: window)
    }
}
