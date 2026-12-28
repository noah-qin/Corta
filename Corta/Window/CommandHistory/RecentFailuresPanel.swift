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
import Observation
import SwiftUI

extension AppDelegate {
    @objc func recentFailures(_ sender: Any?) {
        let panel = failuresPanel ?? RecentFailuresPanel()
        panel.didClose = { [weak self, weak panel] in
            if self?.failuresPanel === panel { self?.failuresPanel = nil }
        }
        failuresPanel = panel
        panel.present()
    }
}

/// A refresh can retain the selected identity or clear it. It never
/// substitutes the new occupant of the same list index.
@Observable
final class FailureSelection {
    private(set) var summary = RecentFailures()
    private(set) var selected: RecentFailures.Target?
    private(set) var notice: String?

    var current: RecentFailures.Row? { summary.rows.first { $0.id == selected } }

    var refreshMessage: String { notice ?? summary.counts }

    func refresh(_ value: RecentFailures) {
        let previous = selected
        summary = value
        notice = nil
        if let previous {
            if !value.rows.contains(where: { $0.id == previous }) {
                report(.expired)
            }
        } else {
            selected = value.rows.first?.id
        }
    }

    @discardableResult
    func move(_ step: Int) -> Bool {
        let rows = summary.rows
        guard !rows.isEmpty else { return false }
        let previous = selected
        let index = rows.firstIndex(where: { $0.id == selected }) ?? (step > 0 ? -1 : rows.count)
        selected = rows[min(rows.count - 1, max(0, index + step))].id
        notice = nil
        return selected != previous
    }

    func report(_ outcome: RecentFailures.Outcome) {
        switch outcome {
        case .expired:
            selected = nil
            notice = L10n.text("failure.expired")
        case .busy: notice = L10n.text("failure.busy")
        case .alternate: notice = L10n.text("failure.alternate")
        case .focused: notice = nil
        }
    }
}

final class RecentFailuresPanel: NSPanel, NSWindowDelegate {
    static let initialSize = NSSize(width: 490, height: 240)
    static let minimumSize = NSSize(width: 410, height: 190)
    let selection = FailureSelection()
    var didClose: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.initialSize),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        identifier = .init("Corta.RecentFailures")
        title = L10n.text("failure.title")
        level = .floating
        hidesOnDeactivate = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .transient]
        let view = RecentFailuresView(
            selection: selection, refresh: { [weak self] in self?.refresh() },
            jump: { [weak self] target in self?.jump(target) },
            inspect: { [weak self] target in self?.jump(target, inspect: true) })
        let content = NSHostingController(rootView: view)
        content.sizingOptions = []
        contentViewController = content
        contentMinSize = Self.minimumSize
        setContentSize(Self.initialSize)
    }

    func present() {
        selection.refresh(RecentFailures(panes: AgentDirectory.panes))
        if !isVisible {
            let shown = min(6, selection.summary.rows.count)
            var size = Self.initialSize
            size.height = max(size.height, 104 + CGFloat(shown) * 58)
            setContentSize(size)
            let host = NSApp.keyWindow ?? NSApp.mainWindow
            if let screen = host?.screen ?? NSScreen.main {
                let anchor = host?.frame ?? screen.visibleFrame
                let origin = NSPoint(x: anchor.midX - frame.width / 2, y: anchor.midY - frame.height / 2)
                setFrame(constrainFrameRect(NSRect(origin: origin, size: frame.size), to: screen), display: true)
            }
        }
        makeKeyAndOrderFront(nil)
        announce(selection.refreshMessage)
    }

    func refresh() {
        selection.refresh(RecentFailures(panes: AgentDirectory.panes))
        announce(selection.refreshMessage)
    }

    func jump(_ target: RecentFailures.Target, inspect: Bool = false) {
        guard selection.summary.rows.contains(where: { $0.id == target }) else { return }
        let outcome = RecentFailures.jump(to: target, in: AgentDirectory.panes)
        selection.report(outcome)
        if outcome == .focused {
            close()
            if inspect {
                AgentDirectory.panes.first { RecentFailures.source($0) == target.source }?
                    .inspectDiagnostics(for: target)
            }
        } else {
            makeKeyAndOrderFront(nil)
            announce(selection.notice)
        }
    }

    private func announce(_ value: String?) {
        guard isVisible, let value else { return }
        NSAccessibility.post(
            element: self, notification: .announcementRequested,
            userInfo: [.announcement: value, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, isVisible else { return false }
        let modifiers = event.modifierFlags.intersection([.option, .control, .command, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers == "r" {
            if !event.isARepeat { refresh() }
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers == "i" {
            if !event.isARepeat, let target = selection.current?.id {
                WorkspaceKeys.consumeUntilRelease(event, localMode: true)
                jump(target, inspect: true)
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            guard selection.move(event.keyCode == 125 ? 1 : -1) else { return true }
            announce(selection.current?.label)
        case 36, 76:
            if !event.isARepeat, let target = selection.current?.id {
                WorkspaceKeys.consumeUntilRelease(event)
                jump(target)
            }
        case 53:
            if !event.isARepeat { close() }
        default: return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) { didClose?() }
}
