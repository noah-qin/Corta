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

extension AppDelegate {
    @objc func quickJump(_ sender: Any?) {
        let host = NSApp.keyWindow?.windowController as? TerminalWindowController
        guard host?.isPrivate != true else { return }
        quickJumpPanel?.close()
        let panel = QuickJumpPanel()
        panel.didClose = { [weak self, weak panel] in
            if self?.quickJumpPanel === panel { self?.quickJumpPanel = nil }
        }
        quickJumpPanel = panel
        panel.present(over: host, delegate: self)
    }
}

final class QuickJumpPanel: NSPanel, NSWindowDelegate {
    private let model: QuickJump
    private weak var owner: AppDelegate?
    private var activating = false
    var didClose: (() -> Void)?
    var activateItem: ((String) -> Bool)?
    var announce: ((String, NSAccessibilityPriorityLevel) -> Void)?
    private(set) var didRequestClose = false

    init(model: QuickJump = QuickJump()) {
        self.model = model
        let size = NSSize(width: 620, height: 416)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isRestorable = false
        isReleasedWhenClosed = false
        title = L10n.text("jump.action")
        identifier = .init("Corta.QuickJump")
        delegate = self
        level = .floating
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .transient]
        let content = NSHostingController(rootView: QuickJumpView(
            model: model, choose: { [weak self] in self?.choose($0) }))
        content.sizingOptions = []
        contentViewController = content
        contentMinSize = NSSize(width: 420, height: 250)
        setContentSize(size)
    }

    func present(over host: TerminalWindowController?, delegate: AppDelegate) {
        owner = delegate
        model.start(over: host, delegate: delegate)
        if let window = host?.window {
            let origin = NSPoint(x: window.frame.midX - frame.width / 2, y: window.frame.midY - frame.height / 2)
            setFrame(constrainFrameRect(NSRect(origin: origin, size: frame.size), to: window.screen), display: false)
        } else {
            center()
        }
        makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if !activating { close() }
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        didClose?()
        didClose = nil
    }

    private func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel) {
        if let announce {
            announce(message, priority)
            return
        }
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: priority.rawValue])
    }

    private func choose(_ id: String, requireVisible: Bool = true) {
        guard !activating, !requireVisible || isVisible else { return }
        activating = true
        defer { activating = false }
        let succeeded: Bool
        if let activateItem {
            succeeded = activateItem(id)
        } else if let owner {
            succeeded = model.activate(id, delegate: owner)
        } else {
            return
        }
        if succeeded {
            didRequestClose = true
            close()
        } else {
            let message = model.notice ?? L10n.text("jump.unavailable")
            postAnnouncement(message, priority: .high)
            if isVisible { makeKeyAndOrderFront(nil) }
        }
    }

    private var composing: Bool { WorkspaceKeys.isComposing(firstResponder) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if composing, WorkspaceKeys.handles(event.keyCode) { return false }
        return handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    func handle(_ event: NSEvent, requireVisible: Bool = true) -> Bool {
        guard event.type == .keyDown, !requireVisible || isVisible, !composing,
              event.modifierFlags.isDisjoint(with: [.option, .control, .command, .shift]) else { return false }
        switch event.keyCode {
        case 125, 126:
            let previous = model.selection
            model.move(event.keyCode == 125 ? 1 : -1)
            guard model.selection != previous else { return true }
            if let selected = model.rows.first(where: { $0.id == model.selection }) {
                postAnnouncement(selected.title + ", " + selected.subtitle, priority: .medium)
            }
        case 36, 76:
            guard !event.isARepeat else { return true }
            if let id = model.selection {
                WorkspaceKeys.consumeUntilRelease(event)
                choose(id, requireVisible: requireVisible)
            }
        case 53:
            guard !event.isARepeat else { return true }
            if !model.query.isEmpty {
                model.query = ""
            } else {
                didRequestClose = true
                close()
            }
        default: return false
        }
        return true
    }
}

private struct QuickJumpView: View {
    @Bindable var model: QuickJump
    let choose: (String) -> Void
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField(L10n.text("jump.placeholder"), text: $model.query)
                        .accessibilityLabel(L10n.text("jump.placeholder"))
                        .textFieldStyle(.plain).focused($editing).autocorrectionDisabled()
                        .accessibilityIdentifier("jump.field")
                }
                .padding(.horizontal, 12).frame(height: 32)
                .glassEffect(.regular, in: Capsule())
                .contentShape(.capsule).onTapGesture { editing = true }
                Toggle(L10n.text("jump.worktrees"), isOn: $model.onlyWorktrees)
                    .toggleStyle(.button).controlSize(.regular).fixedSize()
            }
            .padding(14)
            if let notice = model.notice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.primary)
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(.orange.opacity(0.12), in: .rect(cornerRadius: CortaDesign.Radius.control))
                    .padding(.horizontal, 14).padding(.bottom, 10)
                    .accessibilityIdentifier("jump.notice")
            }
            Divider()
            if model.rows.isEmpty {
                ContentUnavailableView(L10n.text("jump.empty"), systemImage: "magnifyingglass")
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(model.rows) { item in
                                row(item, selected: item.id == model.selection)
                            }
                        }.padding(8)
                    }
                    .onChange(of: model.selection, initial: true) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
        }
        .onAppear { editing = true }
        .onChange(of: model.notice) { _, notice in
            if notice != nil { editing = true }
        }
    }

    private func label(_ action: QuickJump.Item.Action) -> String {
        switch action {
        case .focus: L10n.text("jump.focus")
        case .failure: L10n.text("jump.failure")
        case .workspace: L10n.text("jump.layout")
        case .directory: L10n.text("jump.folder")
        }
    }

    private func row(_ item: QuickJump.Item, selected: Bool) -> some View {
        Button { choose(item.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.title).font(.body.weight(.medium))
                    Text(verbatim: item.subtitle).font(.callout).foregroundStyle(.secondary).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(verbatim: label(item.action)).font(.callout).foregroundStyle(.secondary).layoutPriority(1)
                if selected { Image(systemName: "return").foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: CortaDesign.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}
