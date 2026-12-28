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

/// Keep AppKit's field editor and search buttons, but draw one ring around
/// the whole control, including the padding, as in Settings.
final class WorkspaceFieldContainer: NSView {
    let field: NSTextField
    private let glass = NSGlassEffectView()
    private var observation: NSKeyValueObservation?

    init(_ field: NSTextField) {
        self.field = field
        super.init(frame: NSRect(x: 0, y: 0, width: 288, height: 30))
        wantsLayer = true
        layer?.cornerRadius = bounds.height / 2
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        glass.frame = bounds
        glass.cornerRadius = bounds.height / 2
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        var inset: CGFloat = 12
        if let search = field.cell as? NSSearchFieldCell {
            search.searchButtonCell = nil
            let icon = NSImageView(frame: NSRect(x: 10, y: 8, width: 14, height: 14))
            icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
            icon.setAccessibilityElement(false)
            addSubview(icon)
            inset = 30
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            if let window { center.removeObserver(self, name: name, object: window) }
            if let newWindow {
                center.addObserver(self, selector: #selector(refresh(_:)), name: name, object: newWindow)
            }
        }
        super.viewWillMove(toWindow: newWindow)
        observation = newWindow?.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            Task { @MainActor in self?.needsLayout = true }
        }
    }

    @objc private func refresh(_ notification: Notification) { needsLayout = true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let focused = window?.firstResponder.map { $0 === field || $0 === field.currentEditor() } ?? false
        applySurface(.current(in: effectiveAppearance), focused: focused, active: window?.isKeyWindow == true)
    }

    func applySurface(_ flags: GlassAccessibility, focused: Bool, active: Bool) {
        glass.isHidden = flags.reduceTransparency
        let focus = flags.focusWidth(focused: focused, active: active)
        let ring = flags.increaseContrast ? NSColor.labelColor : NSColor.controlAccentColor.withAlphaComponent(0.7)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = flags.reduceTransparency ? NSColor.windowBackgroundColor.cgColor : nil
            layer?.borderColor = focus > 0 ? ring.cgColor : flags.panelBorder?.cgColor
            layer?.borderWidth = max(flags.edgeWidth, focus)
        }
    }
}
