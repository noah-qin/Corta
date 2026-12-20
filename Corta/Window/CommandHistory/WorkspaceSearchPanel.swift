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
        let size = NSSize(width: 580, height: 434)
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
        contentMinSize = NSSize(width: 432, height: 292)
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
            search.move(event.keyCode == 125 ? 1 : -1)
            if let row = search.current {
                NSAccessibility.post(element: self, notification: .announcementRequested,
                                     userInfo: [.announcement: label(for: row),
                                                .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        case 36, 76:
            guard !event.isARepeat, !search.running else { return true }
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
                    TextField(L10n.text("workspaceFind.placeholder"), text: $search.query)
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
                    Button(L10n.text("common.cancel")) { search.reset() }.buttonStyle(.glass)
                } else {
                    Button(L10n.text("search.placeholder")) { search.start() }
                        .buttonStyle(.glassProminent).tint(.blue)
                        .disabled(!search.canSearch).accessibilityIdentifier("workspaceFind.submit")
                }
            }
            .padding(14)
            Divider()
            if search.rows.isEmpty {
                VStack(spacing: 14) {
                    if search.running {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "text.magnifyingglass")
                            .font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    status.multilineTextAlignment(.center).frame(maxWidth: 344)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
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
                            .buttonStyle(.glass).accessibilityIdentifier("workspaceFind.older")
                    }
                }
                .padding(12)
            }
        }
        .onAppear { editing = true }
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
                        result(row, selected: row.id == search.selected)
                    }
                }.padding(8)
            }
            .onChange(of: search.selected, initial: true) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
    }

    private func highlighted(_ excerpt: String) -> AttributedString {
        var value = AttributedString(excerpt)
        if !search.query.isEmpty {
            let match = value.range(of: search.query, options: [.caseInsensitive, .backwards])
                ?? visibleQueryPrefix(in: value)
            if let match {
                value[match].inlinePresentationIntent = .stronglyEmphasized
                value[match].backgroundColor = Color.accentColor.opacity(0.13)
            }
        }
        return value
    }

    /// A long query can outgrow the excerpt. Highlight the visible prefix
    /// rather than leaving the match unmarked.
    private func visibleQueryPrefix(in value: AttributedString) -> Range<AttributedString.Index>? {
        var length = search.query.count
        while length > 0 {
            let prefix = String(search.query.prefix(length))
            if let match = value.range(of: prefix, options: [.caseInsensitive, .backwards]) {
                return match
            }
            length -= 1
        }
        return nil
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
                    Text(highlighted(row.hit.excerpt)).font(.system(.body, design: .monospaced)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "return").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
