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

/// An inline status with no text input surface. A short split can
/// scroll every action into view, including the selectable, expanded path.
final class WorkspacePaneCard: NSView {
    struct Action {
        var title: String
        var identifier: String
        var fullTitle: String?
        var perform: () -> Void
    }

    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    private final class Button: NSButton {
        var onFocus: (() -> Void)?
        var consumesReturnUntilRelease = false

        // AppKit can insert internal views into nextKeyView.
        // Keep Tab within the actions the card actually offers.
        weak var nextAction: Button?
        weak var previousAction: Button?
        override var acceptsFirstResponder: Bool { true }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocus?()
            scrollToVisible(bounds.insetBy(dx: -3, dy: -4))
            return true
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76 {
                if !event.isARepeat {
                    if consumesReturnUntilRelease { WorkspaceKeys.consumeUntilRelease(event) }
                    performClick(nil)
                }
                return
            }
            if event.keyCode == 48, event.modifierFlags.isDisjoint(with: [.control, .command, .option]) {
                let next = event.modifierFlags.contains(.shift) ? previousAction : nextAction
                if let next { window?.makeFirstResponder(next) }
                return
            }
            super.keyDown(with: event)
        }
    }

    private let scroll = NSScrollView()
    private let document = Document()
    private let icon = NSImageView()
    private let location = NSTextField(labelWithString: "")
    private let title = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let path = NSTextField(wrappingLabelWithString: "")
    private let disclosure = Button()
    private var handlers: [Action] = []
    private var buttons: [Button] = []
    private var lastAccessibilityLabel = ""
    private weak var pane: TerminalPaneViewController?
    var primary: NSButton? { buttons.first }
    var locationText: String? { location.stringValue.isEmpty ? nil : location.stringValue }

    init(pane: TerminalPaneViewController) {
        self.pane = pane
        super.init(frame: pane.view.bounds)
        autoresizingMask = [.width, .height]
        identifier = .init("Corta.WorkspaceCard")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("workspace.card")
        addSubview(scroll)
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        icon.symbolConfiguration = .init(pointSize: 25, weight: .regular)
        icon.setAccessibilityElement(false)
        for view in [icon, location, title, message, path, disclosure] { document.addSubview(view) }
        for label in [location, title, message, path] { label.alignment = .center }
        location.font = .systemFont(ofSize: 11, weight: .medium)
        location.textColor = .secondaryLabelColor
        location.lineBreakMode = .byTruncatingMiddle
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        path.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        path.lineBreakMode = .byCharWrapping
        path.isSelectable = true
        path.isHidden = true
        disclosure.isBordered = false
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        disclosure.imagePosition = .imageLeading
        disclosure.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        disclosure.cell?.lineBreakMode = .byTruncatingMiddle
        disclosure.contentTintColor = .secondaryLabelColor
        disclosure.setAccessibilityLabel(L10n.text("workspace.fullPath"))
        disclosure.target = self
        disclosure.action = #selector(toggleDetails)
        disclosure.setAccessibilityIdentifier("workspace.details")
        disclosure.onFocus = { [weak pane] in
            if let pane { pane.splitController?.noteFocus(pane) }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ content: PaneStatusPanel.Content, localTarget: String? = nil, actions: [Action]) {
        let hadFocus = containsResponder
        icon.image = NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil)
        icon.contentTintColor = content.tint
        title.stringValue = content.title
        message.stringValue = content.body
        message.isHidden = content.body.isEmpty
        updatePath(content.details, localTarget: localTarget)
        for button in buttons { button.removeFromSuperview() }
        handlers = actions
        buttons = actions.enumerated().map { index, action in
            let button = Button(title: action.title, target: self, action: #selector(choose(_:)))
            button.tag = index
            button.consumesReturnUntilRelease = ["retry", "homeOnce", "local"].contains(action.identifier)
            let home = action.identifier == "homeOnce"
            button.bezelStyle = home ? .push : .glass
            button.controlSize = home ? .regular : .large
            button.cell?.lineBreakMode = .byTruncatingMiddle
            button.toolTip = action.fullTitle ?? action.title
            button.setAccessibilityIdentifier("workspace." + action.identifier)
            button.setAccessibilityLabel(action.fullTitle ?? action.title)
            button.onFocus = disclosure.onFocus
            if index == 0 && action.identifier != "cancelStart" {
                button.bezelColor = .controlAccentColor
                button.tintProminence = .primary
                button.font = .systemFont(ofSize: 13, weight: .medium)
            }
            if home {
                button.isBordered = false
                button.font = .systemFont(ofSize: 12)
                button.contentTintColor = .secondaryLabelColor
                button.image = NSImage(systemSymbolName: "house", accessibilityDescription: nil)
                button.imagePosition = .imageLeading
                button.symbolConfiguration = .init(pointSize: 11, weight: .regular)
            }
            document.addSubview(button)
            return button
        }
        let steps = buttons + (disclosure.isHidden ? [] : [disclosure])
        for (index, step) in steps.enumerated() {
            step.nextAction = steps[(index + 1) % steps.count]
            step.previousAction = steps[(index + steps.count - 1) % steps.count]
            step.nextKeyView = step.nextAction
        }
        refreshLocation()
        needsLayout = true
        if hadFocus, let primary { window?.makeFirstResponder(primary) }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    var containsResponder: Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return view === self || view.isDescendant(of: self)
    }

    func refreshLocation(name override: String? = nil) {
        guard let pane, let split = pane.splitController, split.tree != nil else { return }
        let name = override ?? pane.workspaceLocation
        if location.stringValue != name {
            location.stringValue = name
            location.toolTip = name
            pane.paneHeader.refresh()
            needsLayout = true
        }
        let label = [name, title.stringValue, message.stringValue, path.stringValue]
            .filter { !$0.isEmpty }.joined(separator: ". ")
        if label != lastAccessibilityLabel {
            lastAccessibilityLabel = label
            setAccessibilityLabel(label)
            primary?.setAccessibilityHelp(label)
        }
    }

    @objc private func toggleDetails() {
        guard let pane, !pane.didTeardown, pane.workspaceRecovery.card === self else { return }
        window?.makeFirstResponder(disclosure)
        path.isHidden = disclosure.state != .on
        disclosure.image = NSImage(
            systemSymbolName: path.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        needsLayout = true
        layoutSubtreeIfNeeded()
        let target: NSView = path.isHidden ? disclosure : path
        target.scrollToVisible(target.bounds)
    }

    @objc private func choose(_ sender: NSButton) {
        // A late action from a removed button must not invoke a new
        // choice at the same index, such as Cancel in place of Retry.
        guard buttons.indices.contains(sender.tag), buttons[sender.tag] === sender,
            let pane, !pane.didTeardown, pane.workspaceRecovery.card === self else { return }
        pane.splitController?.noteFocus(pane)
        window?.makeFirstResponder(sender)
        handlers[sender.tag].perform()
    }

    override func mouseDown(with event: NSEvent) {
        if let pane { pane.splitController?.takeFocus(pane) }
    }

    private func updatePath(_ value: String?, localTarget: String?) {
        path.stringValue = value ?? ""
        path.toolTip = value
        let display = localTarget ?? (path.stringValue as NSString).abbreviatingWithTildeInPath
        let prefix = localTarget == nil ? "" : L10n.text("status.local") + " · "
        disclosure.title = prefix + Self.shortPath(display)
        disclosure.toolTip = value
        disclosure.setAccessibilityHelp(value)
        disclosure.isHidden = path.stringValue.isEmpty
        disclosure.state = .off
        disclosure.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        path.isHidden = true
    }

    private static func shortPath(_ path: String) -> String {
        guard path.count > 32 else { return path }
        let parts = path.split(separator: "/")
        guard parts.count > 2 else { return path }
        return "…/" + parts.suffix(2).joined(separator: "/")
    }

    override func layout() {
        super.layout()
        let header = pane?.showsHeader == true
        let top = (pane?.chromeOverlap ?? 0) + (header ? PaneHeader.height : 0)
        let available = max(1, bounds.height - top)
        let width = min(path.isHidden ? 420 : 640, max(1, bounds.width))
        let inner = max(1, width - (width < 310 ? 24 : 32))
        let compact = available < 210
        var offset: CGFloat = 10

        func place(_ view: NSView, span: CGFloat, height: CGFloat, gap: CGFloat) {
            view.frame = NSRect(x: floor((width - span) / 2), y: offset, width: span, height: height)
            offset += height + (compact ? min(4, gap) : gap)
        }
        func label(_ field: NSTextField, gap: CGFloat) {
            let span = field === path ? inner : min(inner, 340)
            if field === path {
                field.alignment = field.intrinsicContentSize.width > span ? .left : .center
            }
            let rect = NSRect(x: 0, y: 0, width: span, height: 2_000)
            let size = field.cell?.cellSize(forBounds: rect)
            place(field, span: span, height: ceil(size?.height ?? 18), gap: gap)
        }

        location.isHidden = header || locationText == nil
        if !location.isHidden { label(location, gap: 10) }
        icon.isHidden = compact
        if !compact { place(icon, span: inner, height: 34, gap: 10) }
        label(title, gap: 5)
        if !message.isHidden { label(message, gap: 6) }
        if !disclosure.isHidden {
            let span = min(inner, disclosure.intrinsicContentSize.width + 12)
            place(disclosure, span: span, height: 22, gap: 4)
        }
        if !path.isHidden { label(path, gap: 6) }
        offset += compact ? 4 : 10
        let total = placeActions(width: inner, center: width / 2, at: offset) + 10
        let height = min(total, available)
        scroll.frame = NSRect(x: floor((bounds.width - width) / 2), y: floor((available - height) / 2),
                              width: width, height: height)
        document.frame.size = NSSize(width: width, height: total)
        if height < total, let focused = window?.firstResponder as? Button, focused.isDescendant(of: self),
            path.isHidden, !focused.visibleRect.contains(focused.bounds) {
            focused.scrollToVisible(focused.bounds)
        }
    }
}

private extension WorkspacePaneCard {
    /// Keep the usual actions side by side at their natural widths. Long
    /// translations and narrow splits can add a row without stretching it.
    func placeActions(width: CGFloat, center: CGFloat, at start: CGFloat) -> CGFloat {
        let gap: CGFloat = width < 300 ? 8 : 12
        var offset = start
        var row: [Button] = []
        var span: CGFloat = 0
        func placeRow() {
            var left = floor(center - span / 2)
            let height = row.map { $0.frame.height }.max() ?? 0
            for item in row {
                item.frame.origin = NSPoint(x: left, y: offset + floor((height - item.frame.height) / 2))
                left += item.frame.width + gap
            }
            offset += height
            row.removeAll(keepingCapacity: true)
            span = 0
        }
        let padding: CGFloat = width < 300 ? 0 : 4
        for button in buttons {
            let size = button.intrinsicContentSize
            let length = min(width, max(72, ceil(size.width) + padding))
            if !row.isEmpty && (!button.isBordered || span + gap + length > width) {
                placeRow()
                offset += 6
            }
            button.frame.size = NSSize(width: length, height: max(24, ceil(size.height)))
            span += (row.isEmpty ? 0 : gap) + length
            row.append(button)
        }
        placeRow()
        return offset
    }
}
