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
import CortaTerminal
import SwiftUI

extension AppDelegate {
    @objc func findInWorkspace(_ sender: Any?) {
        guard let host = NSApp.keyWindow?.windowController as? TerminalWindowController,
              let scope = LiveWorkspaceSearch(host), let window = host.window else { return }
        workspaceSearchPanel?.close()
        let panel = WorkspaceSearchPanel(scope: scope, name: host.workspaceName ?? "")
        panel.didClose = { [weak self, weak panel] in
            if self?.workspaceSearchPanel === panel { self?.workspaceSearchPanel = nil }
        }
        workspaceSearchPanel = panel
        panel.present(over: window)
    }
}

final class WorkspaceSearchPanel: NSPanel, NSWindowDelegate {
    let search: WorkspaceSearch
    var didClose: (() -> Void)?
    private var revealing = false

    init(scope: any WorkspaceSearchScope, name: String) {
        search = WorkspaceSearch(scope: scope)
        let size = NSSize(width: 680, height: 486)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isRestorable = false
        isReleasedWhenClosed = false
        identifier = .init("Corta.WorkspaceSearch")
        title = L10n.text("workspaceFind.title")
        subtitle = name
        delegate = self
        level = .floating
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .transient]
        let content = NSHostingController(rootView: WorkspaceSearchView(
            search: search, reveal: { [weak self] in self?.reveal($0) }))
        content.sizingOptions = []
        contentViewController = content
        contentMinSize = NSSize(width: 488, height: 334)
        setContentSize(size)
    }

    func present(over host: NSWindow) {
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(dismissSearch),
                                  name: NSWindow.willCloseNotification, object: host)
        notifications.addObserver(self, selector: #selector(dismissSearch),
                                  name: NSApplication.didResignActiveNotification, object: NSApp)
        notifications.addObserver(self, selector: #selector(checkBinding),
                                  name: WorkspaceCoordinator.didChange, object: nil)
        let origin = NSPoint(x: host.frame.midX - frame.width / 2, y: host.frame.midY - frame.height / 2)
        setFrame(constrainFrameRect(NSRect(origin: origin, size: frame.size), to: host.screen), display: false)
        makeKeyAndOrderFront(nil)
    }

    @objc private func dismissSearch() { close() }

    @objc private func checkBinding() {
        if !revealing { search.checkScope() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !revealing else { return }
        close()
    }

    func windowWillClose(_ notification: Notification) {
        let notifications = NotificationCenter.default
        notifications.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        notifications.removeObserver(self, name: NSApplication.didResignActiveNotification, object: NSApp)
        notifications.removeObserver(self, name: WorkspaceCoordinator.didChange, object: nil)
        search.reset()
        search.query = ""
        didClose?()
        didClose = nil
    }

    func reveal(_ id: UUID) {
        guard isVisible else { return }
        revealing = true
        defer { revealing = false }
        if search.reveal(id) { close() } else { makeKeyAndOrderFront(nil) }
    }

    private func label(for row: WorkspaceSearch.Row) -> String {
        [row.breadcrumb, L10n.format("workspaceFind.row", row.hit.rowNumber), row.hit.excerpt].joined(separator: ", ")
    }

    private var composing: Bool { (firstResponder as? NSTextView)?.hasMarkedText() == true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if composing, WorkspaceKeys.handles(event.keyCode) { return false }
        return handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isVisible, !composing,
              event.modifierFlags.isDisjoint(with: [.option, .control, .command, .shift]) else { return false }
        switch event.keyCode {
        case 125, 126:
            guard search.move(event.keyCode == 125 ? 1 : -1) else { return true }
            if let row = search.current {
                NSAccessibility.post(element: self, notification: .announcementRequested,
                                     userInfo: [.announcement: label(for: row),
                                                .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        case 36, 76:
            guard !event.isARepeat else { return true }
            WorkspaceKeys.consumeUntilRelease(event)
            if let row = search.current { reveal(row.id) } else { search.start() }
        case 53:
            if !event.isARepeat { close() }
        default: return false
        }
        return true
    }
}

private struct WorkspaceSearchView: View {
    @Bindable var search: WorkspaceSearch
    let reveal: (UUID) -> Void
    @FocusState private var editing: Bool
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(L10n.text("workspaceFind.placeholder"), text: $search.query)
                        .accessibilityLabel(L10n.text("workspaceFind.placeholder"))
                        .textFieldStyle(.plain).focused($editing).focusEffectDisabled()
                        .autocorrectionDisabled().accessibilityIdentifier("workspaceFind.field")
                }
                .padding(.horizontal, 10).frame(height: 30)
                .glassEffect(.regular, in: Capsule())
                .contentShape(.capsule)
                .onTapGesture { editing = true }
                .overlay {
                    if editing && activeState != .inactive {
                        Capsule().strokeBorder(contrast == .increased ? Color.primary : Color.accentColor.opacity(0.7),
                                               lineWidth: contrast == .increased ? 3 : 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                if search.running {
                    Button(L10n.text("common.cancel")) { search.reset() }.cortaSecondaryGlassButton()
                } else {
                    Button(L10n.text("search.placeholder")) { search.start() }
                        .cortaPrimaryGlassButton()
                        .disabled(!search.canSearch).accessibilityIdentifier("workspaceFind.submit")
                }
            }
            .padding(14)
            filters
            Divider()
            if search.rows.isEmpty {
                emptyState
                    .accessibilityIdentifier("workspaceFind.status")
            } else {
                results
            }
            if search.hasOlder || !search.rows.isEmpty {
                Divider()
                HStack {
                    if !search.rows.isEmpty { status }
                    Spacer(minLength: 0)
                    if search.hasOlder {
                        Button(L10n.text("workspaceFind.older")) { search.nextPage() }
                            .cortaSecondaryGlassButton().layoutPriority(1)
                                .accessibilityIdentifier("workspaceFind.older")
                    }
                }
                .padding(12)
            }
        }
        .onAppear { editing = true }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch search.zeroResultState {
        case .expired:
            CortaEmptyState(symbol: "arrow.trianglehead.2.clockwise", message: search.status) {
                Button(L10n.text("workspaceFind.searchAgain")) { search.start() }
                    .cortaSecondaryGlassButton()
                    .disabled(!search.canSearch)
            }
        case .hasOlder:
            CortaEmptyState(
                symbol: "text.magnifyingglass",
                title: L10n.text("search.noResults"),
                message: search.status)
        case .filteredOut:
            CortaEmptyState(
                symbol: "line.3.horizontal.decrease.circle",
                title: L10n.text("search.noResults"),
                message: L10n.text("workspaceFind.filteredOut")
            ) {
                Button(L10n.text("commandHistory.resetFilters")) { search.clearFiltersAndSearch() }
                    .cortaSecondaryGlassButton()
            }
        case .partialSources:
            CortaEmptyState(
                symbol: "exclamationmark.triangle",
                title: L10n.text("workspaceFind.partialZero"),
                message: search.status)
        case .noMatches:
            CortaEmptyState(
                symbol: "text.magnifyingglass",
                title: L10n.text("search.noResults"),
                message: search.status)
        case .none:
            CortaEmptyState(symbol: "text.magnifyingglass", message: search.status, busy: search.running)
        }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Toggle(L10n.text("workspaceFind.allWindows"), isOn: $search.allWindows)
                .toggleStyle(.checkbox)
            Picker(L10n.text("workspaceFind.output"), selection: $search.output) {
                ForEach(WorkspaceOutput.Filter.allCases, id: \.self) { option in
                    Text(verbatim: L10n.text("workspaceFind." + option.rawValue)).tag(option)
                }
            }.labelsHidden().fixedSize()
            TextField(L10n.text("workspaceFind.metadata"), text: $search.metadata)
                .accessibilityLabel(L10n.text("workspaceFind.metadata"))
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .accessibilityIdentifier("workspaceFind.metadata")
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    private var status: some View {
        Text(verbatim: search.status)
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("workspaceFind.status")
    }

    private var results: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(search.rows) { row in
                        HStack(spacing: 4) {
                            result(row, selected: row.id == search.selected)
                            if row.command != nil {
                                Button { search.copy(row.id) } label: {
                                    Image(systemName: search.copying ? "clock" : "doc.on.doc")
                                }
                                .buttonStyle(.borderless).disabled(search.copying)
                                .help(L10n.text("context.copyCommandOutput"))
                                .accessibilityLabel(L10n.text("context.copyCommandOutput"))
                            }
                        }
                    }
                }.padding(8)
            }
            .onChange(of: search.selected, initial: true) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }

    private func highlighted(_ row: WorkspaceSearch.Row) -> AttributedString {
        var value = AttributedString(row.hit.excerpt)
        if let match = row.matchRange,
            let start = AttributedString.Index(match.lowerBound, within: value),
            let end = AttributedString.Index(match.upperBound, within: value) {
            value[start..<end].inlinePresentationIntent = .stronglyEmphasized
            value[start..<end].backgroundColor = Color.accentColor.opacity(0.13)
        }
        return value
    }

    private func result(_ row: WorkspaceSearch.Row, selected: Bool) -> some View {
        Button { reveal(row.id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: row.breadcrumb).truncationMode(.middle)
                        Text(verbatim: L10n.format("workspaceFind.row", row.hit.rowNumber))
                            .monospacedDigit().layoutPriority(1)
                    }
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Text(highlighted(row)).font(.system(.body, design: .monospaced)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "return").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                in: RoundedRectangle(cornerRadius: CortaDesign.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
