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

/// The card a pane says it stopped with — a session that ended, a
/// connection that failed, a pane that could not start: a symbol, a title,
/// one plain sentence, what the next step costs, the raw detail behind a
/// Details disclosure, and the actions. One design for every way a pane
/// stops, so none of them reads as a different kind of trouble.
///
/// Said in words with a symbol, never by colour alone: the tint is
/// emphasis, and the title carries the meaning.
@MainActor
final class PaneStatusPanel: NSView {
    struct Content {
        var symbol: String
        var tint: NSColor
        var title: String
        var body: String
        /// What the primary action does to what is on screen.
        var note: String?
        /// The raw reason — an exit code, an errno, ssh's own words —
        /// selectable, behind Details.
        var details: String?
    }

    struct Action {
        var title: String
        var isPrimary = false
        var handler: () -> Void
    }

    let content: Content
    private(set) var buttons: [NSButton] = []
    private var handlers: [() -> Void] = []
    private var detailsBox: NSView?
    private(set) var detailsToggle: NSButton?

    /// Widest the text runs, so a sentence stays a sentence in a wide pane.
    static let textWidth: CGFloat = 340
    static let cornerRadius = CortaDesign.Radius.panel
    private let glass = NSGlassEffectView()

    init(_ content: Content, actions: [Action]) {
        self.content = content
        super.init(frame: .zero)
        let surface = installCard()

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: content.symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 26, weight: .medium)
        icon.contentTintColor = content.tint
        icon.setAccessibilityElement(false)

        let title = NSTextField(wrappingLabelWithString: content.title)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.alignment = .center
        title.isSelectable = false

        let body = Self.wrapping(content.body, size: 12, color: .secondaryLabelColor)
        var views: [NSView] = [icon, title, body]
        if let note = content.note {
            views.append(Self.wrapping(note, size: 11, color: .tertiaryLabelColor))
        }
        if let details = content.details, !details.isEmpty {
            // One arranged view: the box starts hidden, and a hidden view's
            // custom spacing is dropped with it.
            let (toggle, box) = makeDetails(details)
            let group = NSStackView(views: [toggle, box])
            group.orientation = .vertical
            group.alignment = .centerX
            group.spacing = 6
            views.append(group)
        }
        let row = makeActionRow(actions)
        views.append(row)

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: icon)
        stack.setCustomSpacing(14, after: views[views.count - 2])
        stack.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -22),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: Self.textWidth),
        ])
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateColors),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateColors()

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([content.title, content.body, content.note].compactMap { $0 }.joined(separator: ". "))
    }

    /// The rounded glass card, its border and shadow; returns the surface
    /// the content goes on.
    private func installCard() -> NSView {
        wantsLayer = true
        identifier = NSUserInterfaceItemIdentifier("Corta.StatusPanel")
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        // Through `NSView.shadow`: AppKit owns a layer-backed view's layer
        // shadow and dropped one set there, leaving a card with no edge on a
        // light terminal.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        self.shadow = shadow
        // Liquid Glass, as the find bar and the palette float on; the system
        // makes it opaque under Reduce Transparency.
        glass.cornerRadius = Self.cornerRadius
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let surface = NSView()
        surface.wantsLayer = true
        surface.layer?.cornerRadius = Self.cornerRadius
        surface.layer?.cornerCurve = .continuous
        glass.contentView = surface
        return surface
    }

    /// The actions side by side, the primary one in the accent colour.
    private func makeActionRow(_ actions: [Action]) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        for (index, action) in actions.enumerated() {
            let button = CortaGlassButton(title: action.title, target: self,
                                          action: #selector(runAction(_:)))
            button.tag = index
            button.applyCortaGlass(primary: action.isPrimary)
            row.addArrangedSubview(button)
            buttons.append(button)
            handlers.append(action.handler)
        }
        return row
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func wrapping(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size)
        label.textColor = color
        label.alignment = .center
        label.isSelectable = false
        label.widthAnchor.constraint(lessThanOrEqualToConstant: textWidth).isActive = true
        return label
    }

    private func makeDetails(_ details: String) -> (NSView, NSView) {
        let toggle = NSButton(title: L10n.text("panel.details"), target: self, action: #selector(toggleDetails(_:)))
        toggle.bezelStyle = .glass
        toggle.setButtonType(.pushOnPushOff)
        toggle.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        toggle.alternateImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        toggle.imagePosition = .imageLeading
        toggle.setAccessibilityLabel(L10n.text("panel.details"))
        toggle.font = .systemFont(ofSize: 11, weight: .medium)
        toggle.contentTintColor = .secondaryLabelColor
        toggle.setAccessibilityIdentifier("status-panel-details")
        detailsToggle = toggle

        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = CortaDesign.Radius.control
        box.layer?.cornerCurve = .continuous
        let text = NSTextField(wrappingLabelWithString: details)
        text.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        text.textColor = .secondaryLabelColor
        text.isSelectable = true
        text.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            text.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            text.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            box.widthAnchor.constraint(equalToConstant: Self.textWidth),
        ])
        box.isHidden = true
        detailsBox = box
        return (toggle, box)
    }

    @objc private func toggleDetails(_ sender: NSButton) {
        detailsBox?.isHidden = sender.state != .on
    }

    var isShowingDetails: Bool { detailsBox?.isHidden == false }

    @objc private func runAction(_ sender: NSButton) {
        guard handlers.indices.contains(sender.tag) else { return }
        handlers[sender.tag]()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    /// Resolved against this view's own appearance: a `cgColor` read outside
    /// it takes the process's, and a dark window got a white card.
    @objc private func updateColors() {
        applySurface(.current(in: effectiveAppearance))
    }

    func applySurface(_ flags: GlassAccessibility) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let edge = NSColor(white: dark ? 1 : 0, alpha: 0.14)
            layer?.borderColor = (flags.increaseContrast ? NSColor.labelColor : edge).cgColor
            glass.contentView?.layer?.backgroundColor = flags.reduceTransparency
                ? NSColor.windowBackgroundColor.cgColor : nil
            detailsBox?.layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        }
    }
}

/// Lays a `PaneStatusPanel` over a pane: the pane dimmed behind it, or a
/// plain background where there is nothing to show. Clicks outside the
/// panel go through to the terminal, so what it last showed can still be
/// selected and copied.
@MainActor
final class PaneStatusOverlay: NSView {
    enum Backdrop {
        /// The last output, lightly dimmed and still readable.
        case dim
        /// Nothing behind worth showing: the window background.
        case opaque
    }

    let panel: PaneStatusPanel
    let backdrop: Backdrop

    init(panel: PaneStatusPanel, backdrop: Backdrop) {
        self.panel = panel
        self.backdrop = backdrop
        super.init(frame: .zero)
        wantsLayer = true
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Centred in `view`, clear of its edges.
    func present(in view: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topAnchor.constraint(equalTo: view.topAnchor),
            bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        panel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panel)
        var constraints = [
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            panel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
        ]
        // Wanted, not required: a short pane squeezes the panel to its edges.
        let center = panel.centerYAnchor.constraint(equalTo: centerYAnchor)
        center.priority = .defaultHigh
        constraints.append(center)
        NSLayoutConstraint.activate(constraints)
    }

    /// The panel takes clicks; the dim does not.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if backdrop == .dim, hit === self { return nil }
        return hit
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch backdrop {
            case .dim:
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                // Darker, never lighter: a white veil on a light terminal
                // left the white card nothing to stand out from.
                layer?.backgroundColor =
                    (dark ? NSColor(white: 0, alpha: 0.40) : NSColor(white: 0, alpha: 0.08)).cgColor
            case .opaque:
                layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
        }
    }
}
