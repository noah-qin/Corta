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
import SwiftUI

/// The two accessibility settings the glass views answer to, normally read
/// from SwiftUI's environment. Fixed only by the development build's glass
/// preview (`GlassAppearancePreview`), which shows every combination at once;
/// SwiftUI offers no way to set Reduce Transparency for one view.
struct GlassAccessibility: Equatable {
    var reduceTransparency: Bool
    var increaseContrast: Bool

    /// The edge an opaque or high-contrast surface draws; nil for plain
    /// glass, whose material is its edge.
    var panelBorder: NSColor? {
        if increaseContrast { return .labelColor }
        if reduceTransparency { return .separatorColor }
        return nil
    }
}

extension View {
    /// Liquid Glass in `shape`, or under Reduce Transparency an opaque
    /// window-background fill instead. Not tinted glass: a tinted glass
    /// surface is composited above the view's overlays, and covered the
    /// drawn border both settings together call for (seen in the glass
    /// preview).
    @ViewBuilder
    func cortaGlass<S: Shape>(in shape: S, opaque: Bool) -> some View {
        if opaque {
            background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else {
            glassEffect(.regular, in: shape)
        }
    }
}

/// What the search bar shows, written by `PaneSearch` and read by
/// `SearchBarView`. The field's text is not here: it lives in the
/// `NSSearchField` the bar wraps, which `PaneSearch` owns.
@MainActor
@Observable
final class SearchBarModel {
    var countText = ""
    var canNavigateMatches = false
    var isCompact = false
    /// Whether a timed-out regex sweep has an older part to read.
    var canSearchOlder = false
    var caseSensitive = false
    var regex = false
    var onToggleCase: () -> Void = {}
    var onSearchOlder: () -> Void = {}
    var onToggleRegex: () -> Void = {}
    var onPrevious: () -> Void = {}
    var onNext: () -> Void = {}
    var onClose: () -> Void = {}
}

/// The pane's find bar: a glass pill floating over the output, in SwiftUI.
///
/// The text field stays an `NSSearchField` (`SearchFieldRepresentable`):
/// `PaneSearch` gives it focus through `makeFirstResponder`, reads Return
/// and Esc through its delegate, and the IME marks text in it as in any
/// AppKit field — none of which a SwiftUI `TextField` in a hosted pane does
/// the same way.
///
/// Reduce Transparency and Increase Contrast are environment values here:
/// an opaque fill and a drawn border, as for the command palette.
struct SearchBarView: View {
    let model: SearchBarModel
    let field: NSSearchField
    /// Nil: the system's settings.
    var accessibilityOverride: GlassAccessibility?

    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.colorSchemeContrast) private var systemContrast

    private var accessibility: GlassAccessibility {
        accessibilityOverride ?? GlassAccessibility(
            reduceTransparency: systemReduceTransparency,
            increaseContrast: systemContrast == .increased)
    }
    private var reduceTransparency: Bool { accessibility.reduceTransparency }
    private var increasedContrast: Bool { accessibility.increaseContrast }

    var body: some View {
        GlassEffectContainer {
            let layout = model.isCompact
                ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 3))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                query
                actions
            }
            // A compact pill: at 7pt and 22pt buttons it stood 36pt tall and
            // 440pt wide over the output, more bar than the job needs.
            .padding(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 6))
            // Untinted: a window-background tint matched the terminal's own
            // background and the pill vanished into it.
            .cortaGlass(in: .rect(cornerRadius: CortaDesign.Radius.card), opaque: reduceTransparency)
            // Glass over a flat terminal background has nothing to refract,
            // so on its own it read as no bar at all: a hairline and a soft
            // shadow lift it off the output. Increase Contrast gets the
            // stronger edge.
            .overlay(RoundedRectangle(cornerRadius: CortaDesign.Radius.card).strokeBorder(borderColor, lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var query: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(Self.symbolFont)
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
            SearchFieldRepresentable(field: field)
                .frame(minWidth: 64, idealWidth: 160, maxWidth: 160)
                .layoutPriority(-1)
            Text(model.countText)
                .font(.system(size: NSFont.smallSystemFontSize).monospacedDigit())
                .foregroundStyle(secondary)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 44, maxWidth: 96, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if model.canSearchOlder {
                button("arrow.up.to.line", L10n.text("search.searchOlder"), action: model.onSearchOlder)
            }
            if !model.isCompact {
                Divider().frame(height: 16).padding(.trailing, 4)
            }
            toggle("textformat", L10n.text("search.caseSensitive"), isOn: model.caseSensitive,
                action: model.onToggleCase)
                .padding(.trailing, -4)
            toggle("asterisk", L10n.text("search.regex"), isOn: model.regex,
                action: model.onToggleRegex)
                .padding(.trailing, 2)
            HStack(spacing: 2) {
                button("chevron.up", L10n.text("search.previousMatch"), action: model.onPrevious)
                button("chevron.down", L10n.text("search.nextMatch"), action: model.onNext)
            }
            .disabled(!model.canNavigateMatches)
            button("xmark", L10n.text("search.close"), action: model.onClose)
        }
    }

    static func makeField() -> NSSearchField {
        let field = NSSearchField()
        field.cell = PaneFindCell(textCell: "")
        field.isEditable = true
        let name = L10n.text("search.placeholder")
        field.placeholderString = name
        field.setAccessibilityLabel(name)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        if let cell = field.cell as? NSSearchFieldCell {
            // AppKit exposes the cell as the editable element inside the hosting view.
            cell.setAccessibilityLabel(name)
            cell.searchButtonCell = nil
            cell.cancelButtonCell = nil
        }
        return field
    }

    /// The bar as an AppKit view for the pane to place: it sizes itself.
    static func hostingView(model: SearchBarModel, field: NSSearchField) -> NSView {
        let hosting = NSHostingView(rootView: SearchBarView(model: model, field: field))
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        return hosting
    }

    private static let symbolFont = Font.system(size: 11, weight: .semibold).leading(.tight)
    /// Each button's square hit area.
    private static let buttonSide = CortaDesign.Metrics.compactTarget

    private var secondary: Color {
        increasedContrast ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor)
    }

    private var borderColor: Color {
        increasedContrast ? Color(nsColor: .labelColor) : Color(nsColor: .separatorColor)
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Self.symbolFont)
                .frame(width: Self.buttonSide, height: Self.buttonSide)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(secondary)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Tint for a glance; the accessibility value states it outright.
    private func toggle(
        _ symbol: String, _ label: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Self.symbolFont)
                .frame(width: Self.buttonSide, height: Self.buttonSide)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if isOn { Capsule().frame(width: 12, height: 2).allowsHitTesting(false) }
        }
        .foregroundStyle(isOn ? Color.accentColor : secondary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "1" : "0")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The bar's `NSSearchField`, owned by `PaneSearch` and only placed here.
private struct SearchFieldRepresentable: NSViewRepresentable {
    let field: NSSearchField

    func makeNSView(context: Context) -> NSSearchField { field }
    func updateNSView(_ nsView: NSSearchField, context: Context) {}
}

/// The standard editor handles Find Next in the query itself. Only this
/// field needs to route the two navigation actions to the terminal.
private final class PaneFindCell: NSSearchFieldCell {
    private lazy var editor = PaneFindEditor(frame: .zero)

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        return editor
    }
}

private final class PaneFindEditor: NSTextView {
    private func navigationTarget(_ item: NSMenuItem) -> PaneSearch? {
        guard item.action == #selector(NSTextView.performFindPanelAction(_:)),
            item.tag == 2 || item.tag == 3,
            let field = delegate as? NSSearchField, field.currentEditor() === self
        else { return nil }
        return field.delegate as? PaneSearch
    }

    // With the menu disabled during composition, AppKit can pass the
    // equivalent through as a literal g to the active input method.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if hasMarkedText(), window?.firstResponder === self,
            event.modifierFlags.intersection([.command, .control, .option]) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "g" {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let search = navigationTarget(menuItem) else { return super.validateMenuItem(menuItem) }
        return !hasMarkedText() && !search.matches.isEmpty
    }

    override func performFindPanelAction(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let search = navigationTarget(item) else {
            super.performFindPanelAction(sender)
            return
        }
        guard !hasMarkedText() else { return }
        search.performFindPanelAction(item)
    }
}
