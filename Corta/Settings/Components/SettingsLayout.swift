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

import SwiftUI

/// Shared spacing and neutral surfaces, with separate light and dark treatments
/// and stronger boundaries when Increase Contrast is enabled.
struct SettingsPage<Content: View>: View {
    // The split view has its own gutter. The preset sheet supplies its sheet inset instead.
    var horizontalInset: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CortaDesign.Spacing.section) { content }
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.horizontal, horizontalInset).padding(.vertical, CortaDesign.Spacing.sheet)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(colorScheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(white: 0.975))
        .labeledContentStyle(SettingsLabelStyle())
        .toggleStyle(.switch)
        .controlSize(.regular)
    }
}

struct SettingsSectionAction {
    let title: String
    let symbol: String
    let identifier: String
    var disabled: Bool = false
    var shortcut: KeyEquivalent?
    let handler: () -> Void
}

private struct OptionalKeyboardShortcut: ViewModifier {
    let key: KeyEquivalent?

    func body(content: Content) -> some View {
        if let key {
            content.keyboardShortcut(key)
        } else {
            content
        }
    }
}

struct SettingsSection<Content: View>: View {
    var title: String = ""
    var summary: String = ""
    var action: SettingsSectionAction?
    @ViewBuilder var content: Content

    init(
        _ title: String = "", summary: String = "", action: SettingsSectionAction? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.summary = summary
        self.action = action
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CortaDesign.Spacing.item) {
            if !title.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let action {
                        Button(action: action.handler) { Label(action.title, systemImage: action.symbol) }
                            .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                            .disabled(action.disabled)
                            .modifier(OptionalKeyboardShortcut(key: action.shortcut))
                            .accessibilityLabel(action.title + " · " + title)
                            .accessibilityIdentifier(action.identifier)
                    }
                }.padding(.horizontal, CortaDesign.Spacing.row)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows.indices, id: \.self) { index in
                        if index != rows.startIndex { Divider().padding(.horizontal, CortaDesign.Spacing.row) }
                        rows[index]
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, CortaDesign.Spacing.row)
                            // Center a 24 pt control in a 42 pt row and let taller content grow.
                            .padding(.vertical, 9)
                            .frame(minHeight: 42)
                    }
                }
            }
            .cortaContentSurface()
            if !summary.isEmpty {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, CortaDesign.Spacing.row)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct SettingsLabelStyle: LabeledContentStyle {
    func makeBody(configuration: LabeledContentStyleConfiguration) -> some View {
        // The spacer owns the minimum gap. Stack spacing would be added on both sides.
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            configuration.label.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: CortaDesign.Spacing.row)
            configuration.content
        }
    }
}

/// Reusable selection treatment for previews, with a non-color selection cue.
struct SettingsChoice<Content: View>: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                content
                    .frame(width: 112, height: 76)
                    .clipShape(.rect(cornerRadius: CortaDesign.Radius.card))
                    .overlay(RoundedRectangle(cornerRadius: CortaDesign.Radius.card)
                        .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
                    .padding(CortaDesign.Radius.previewInset)
                    .background(Color(nsColor: .controlBackgroundColor),
                        in: .rect(cornerRadius: CortaDesign.Radius.previewMat))
                    .padding(CortaDesign.Radius.previewInset)
                    .background(selected ? Color.accentColor : .clear,
                        in: .rect(cornerRadius: CortaDesign.Radius.previewRing))
                    .cortaSelectionMark(selected)
                Text(title).font(.callout.weight(selected ? .medium : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .frame(width: 122)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

extension View {
    func settingTarget(_ setting: Setting) -> some View {
        searchTarget(.control(setting))
    }

    func searchTarget(_ destination: SettingsDestination) -> some View {
        background { SettingsHighlight(destination: destination).id(destination) }
    }
}

private struct SettingsHighlight: View {
    @Environment(SettingsNavigation.self) private var navigation: SettingsNavigation?
    let destination: SettingsDestination
    @State private var visible = false

    var body: some View {
        if let navigation, navigation.destination == destination {
            Color.clear
                .background {
                    if visible {
                        SettingsReveal()
                            .padding(-5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .task(id: navigation.request) {
                    visible = true
                    try? await Task.sleep(for: .milliseconds(1500))
                    if !Task.isCancelled { visible = false }
                }
        }
    }
}

private struct SettingsReveal: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsHighlightView { SettingsHighlightView() }
    func updateNSView(_ view: SettingsHighlightView, context: Context) {}
}

final class SettingsHighlightView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
        NSColor.controlAccentColor.withAlphaComponent(0.19).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}
