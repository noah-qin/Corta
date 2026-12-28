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

/// The sidebar's selection, shared by the sidebar, the page and the window
/// controller (which names the window after it).
@MainActor @Observable
final class SettingsNavigation {
    private(set) var destination = SettingsDestination.page(.general)
    private var backStack: [SettingsDestination] = []
    private var forwardStack: [SettingsDestination] = []
    private(set) var request = 0
    private(set) var search = ""
    private(set) var shortcutSearch = ""
    var showHostDetails = false
    var themeEditorRequest = 0

    var selection: SettingsView.Category { destination.category }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func go(to category: SettingsView.Category) {
        search = ""
        open(.page(category))
    }

    func open(_ result: SettingsDestination) {
        if result != destination {
            backStack.append(destination)
            forwardStack.removeAll()
        }
        visit(result)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(destination)
        search = ""
        visit(previous)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(destination)
        search = ""
        visit(next)
    }

    func editFilter(_ text: String) {
        shortcutSearch = text
        if case .command = destination {
            destination = .page(.shortcuts)
            search = ""
        }
    }

    func editSearch(_ text: String) {
        search = text
        // A replacement query may lead elsewhere. Keep the current command
        // in history until the user explicitly clears its filter.
        if SettingsSearch.normalize(text).isEmpty, case .command = destination {
            destination = .page(.shortcuts)
            shortcutSearch = ""
        }
    }

    private func visit(_ result: SettingsDestination) {
        destination = result
        if case .command(let command) = result {
            shortcutSearch = command.title
        } else {
            shortcutSearch = ""
        }
        request += 1
    }
}

/// The category list. AppKit hosts it as the split view's sidebar item, which
/// is what gives it the floating Liquid Glass sidebar; SwiftUI's own
/// `NavigationSplitView` inside a hosting controller drew a flush, opaque one.
struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigation
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    private static let horizontalInset: CGFloat = 12
    // A macOS sidebar cell starts 16 pt inside its list. Widen the list
    // so the whole button stays inside the cell's hit area.
    private static let listExpansion = 16 - horizontalInset

    @State private var searchField = SettingsSearchTextField()
    @State private var highlighted: SettingsDestination?
    @FocusState private var listFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let results = SettingsSearch.results(navigation.search)
        let searching = !SettingsSearch.normalize(navigation.search).isEmpty
        VStack(spacing: 16) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(colorScheme == .dark ? Color(white: 0.65) : Color(white: 0.45))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                SettingsSearchField(
                    field: searchField, text: navigation.search, edit: navigation.editSearch,
                    move: { delta in
                        guard searching, !results.isEmpty else { return }
                        let previous = highlighted
                        if let highlighted, let index = results.firstIndex(of: highlighted) {
                            self.highlighted = results[min(max(index + delta, 0), results.count - 1)]
                        } else {
                            highlighted = delta > 0 ? results.first : results.last
                        }
                        if let highlighted, highlighted != previous { announce(highlighted.label) }
                    },
                    submit: {
                        guard searching, let result = highlighted ?? results.first,
                            results.contains(result) else { return }
                        navigation.open(result)
                    })
                if !navigation.search.isEmpty {
                    Button {
                        navigation.editSearch("")
                    } label: {
                        Image(systemName: "xmark.circle.fill").cortaIconTarget()
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("settings.search.clear"))
                }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background {
                // Only the icon and padding forward clicks. The editor and
                // clear button keep their own selection and tracking.
                Capsule().fill(Color.primary.opacity(0.055))
                    .contentShape(.capsule)
                    .onTapGesture { searchField.window?.makeFirstResponder(searchField) }
                    .accessibilityHidden(true)
            }
            .overlay {
                if searchField.showsFocus {
                    Capsule()
                        .strokeBorder(contrast == .increased ? Color.primary : Color.accentColor.opacity(0.7),
                                      lineWidth: contrast == .increased ? 3 : 2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Self.horizontalInset).padding(.top, 6)
            if searching && results.isEmpty {
                VStack(spacing: CortaDesign.Spacing.item) {
                    Text(L10n.text("settings.search.empty"))
                        .font(.callout).multilineTextAlignment(.center)
                    Button(L10n.text("settings.search.clear")) {
                        navigation.editSearch("")
                        searchField.window?.makeFirstResponder(searchField)
                    }
                    .cortaSecondaryGlassButton()
                }
                .padding(.horizontal, Self.horizontalInset)
                .onAppear {
                    guard (searchField.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
                    announce(L10n.text("settings.search.empty") + " · " + navigation.selection.title)
                }
            }
            ScrollViewReader { proxy in
                List {
                    if searching {
                        ForEach(results) { row($0, searching: true) }
                    } else {
                        ForEach(groups, id: \.self) { group in
                            Section {
                                ForEach(group) { row(.page($0), searching: false) }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .contentMargins(.horizontal, Self.listExpansion, for: .scrollIndicators)
                .padding(.horizontal, -Self.listExpansion)
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onChange(of: highlighted) { _, value in
                    if let value { proxy.scrollTo(value) }
                }
                .onMoveCommand { direction in
                    let current = searching ? navigation.destination : .page(navigation.selection)
                    guard let index = results.firstIndex(of: current) else { return }
                    switch direction {
                    case .up: navigation.open(results[max(0, index - 1)])
                    case .down: navigation.open(results[min(results.count - 1, index + 1)])
                    default: break
                    }
                }
            }
        }
        .onChange(of: navigation.search) { highlighted = nil }
        .background(Color(nsColor: .controlBackgroundColor).ignoresSafeArea())
    }

    private let groups: [[SettingsView.Category]] = [
        [.general, .appearance, .themes], [.terminal, .keyboardMouse, .shortcuts],
        [.connections, .workspaces, .simulator, .privacy],
    ]

    private func row(_ result: SettingsDestination, searching: Bool) -> some View {
        let current = searching ? navigation.destination : .page(navigation.selection)
        let selected = (highlighted ?? current) == result
        return Button {
            navigation.open(result)
            highlighted = nil
            listFocused = !searching
        } label: {
            HStack(spacing: 10) {
                SettingsIconTile(color: result.category.tileColor, symbol: result.category.symbol, size: 24)
                Text(result.label)
                    .font(.system(size: 13))
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(colorScheme == .dark ? Color(white: 0.9) : Color(white: 0.15))
        .background(
            highlighted == result ? Color.accentColor.opacity(0.16) : selected ? Color.primary.opacity(0.07) : .clear,
            in: .rect(cornerRadius: CortaDesign.Radius.control)
        )
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(result.label)
        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
    }
}

/// The window shares its field editor between the sidebar and detail page.
/// Follow the responder even before typing, and only draw for the key window.
@Observable
final class SettingsSearchTextField: NSTextField {
    private(set) var showsFocus = false
    @ObservationIgnored private var responderObservation: NSKeyValueObservation?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            if let window { center.removeObserver(self, name: name, object: window) }
            if let newWindow {
                center.addObserver(self, selector: #selector(updateFocus(_:)), name: name, object: newWindow)
            }
        }
        super.viewWillMove(toWindow: newWindow)
        responderObservation = newWindow?.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            // Check ownership after AppKit finishes handing off the editor.
            Task { @MainActor in self?.updateFocus() }
        }
        if newWindow == nil { showsFocus = false }
    }

    @objc private func updateFocus(_ notification: Notification? = nil) {
        guard let window, window.isKeyWindow, let responder = window.firstResponder else {
            showsFocus = false
            return
        }
        showsFocus = responder === self || responder === currentEditor()
    }
}

/// Intercept editing commands in the field editor so arrows, Return and Escape
/// work without moving focus or interfering with marked text.
struct SettingsSearchField: NSViewRepresentable {
    let field: NSTextField
    let text: String
    let edit: (String) -> Void
    let move: (Int) -> Void
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.placeholderString = L10n.text("settings.search.placeholder")
        field.setAccessibilityLabel(field.placeholderString)
        field.setAccessibilityIdentifier("settings-search")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if !WorkspaceKeys.isComposing(field.currentEditor()), field.stringValue != text {
            field.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsSearchField
        init(_ parent: SettingsSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.edit(field.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !WorkspaceKeys.isComposing(textView) else { return false }
            let keyEvent = NSApp.currentEvent.flatMap { $0.type == .keyDown ? $0 : nil }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.insertNewline(_:)):
                if let keyEvent {
                    guard !keyEvent.isARepeat else { return true }
                    WorkspaceKeys.consumeUntilRelease(keyEvent)
                }
                parent.submit()
            case #selector(NSResponder.cancelOperation(_:)) where !parent.text.isEmpty:
                if keyEvent?.isARepeat == true { return true }
                parent.edit("")
            default: return false
            }
            return true
        }
    }
}
