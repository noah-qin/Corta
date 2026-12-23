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
    func browseWorkspaces(over host: NSWindow?) {
        if let browser = workspaceBrowser,
            browser.isVisible || browser.attachedSheet != nil || browser.sheetParent != nil {
            if let sheet = browser.attachedSheet {
                sheet.makeKeyAndOrderFront(nil)
                return
            }
            browser.makeKeyAndOrderFront(nil)
            return
        }
        guard host?.attachedSheet == nil else { host?.attachedSheet?.makeKeyAndOrderFront(nil); return }
        let browser = WorkspaceBrowser(coordinator: workspaces, host: host)
        workspaceBrowser = browser
        browser.didDismiss = { [weak self, weak browser] in
            if self?.workspaceBrowser === browser { self?.workspaceBrowser = nil }
        }
        browser.present()
    }
}

/// A transient panel never participates in the terminal's view hierarchy.
/// Uses live snapshots, a search field and per-row actions, even with no terminal open.
final class WorkspaceBrowser: NSPanel, NSWindowDelegate {
    enum Intent {
        case project(WorkspaceItem)
        case select(WorkspaceItem), inspect(WorkspaceItem), rename(WorkspaceItem), remove(WorkspaceItem)
        case reuse(WorkspaceItem), relocate(WorkspaceItem)
        case create, review, back, dismiss
    }

    let coordinator: WorkspaceCoordinator
    let selection = WorkspaceSelection()
    private(set) weak var host: NSWindow?
    private(set) weak var source: TerminalWindowController?
    private(set) weak var search: NSSearchField?
    private weak var priorFocus: NSResponder?
    private var outsideClick: Any?
    private var dismissed = false
    private var pathCheck: Task<Void, Never>?
    private var checkedStarts = [UUID: [String]]()
    private var listHeight: CGFloat = 0
    private var reviewMode: WorkspaceReview.Mode?
    var didDismiss: (() -> Void)?

    init(coordinator: WorkspaceCoordinator, host: NSWindow?) {
        self.coordinator = coordinator
        self.host = host
        source = host?.windowController as? TerminalWindowController
        priorFocus = host?.firstResponder
        let screen = (host?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 640)
        let size = NSSize(width: min(564, max(370, screen.width - 14), screen.width),
                          height: min(492, max(320, screen.height - 12), screen.height - 40))
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        delegate = self
        isReleasedWhenClosed = false
        identifier = .init("Corta.SwitchWorkspace")
        title = L10n.text("workspace.group")
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        level = .floating
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace, .transient]
        refresh(reset: true)
        let view = WorkspaceBrowserView(
            selection: selection, fieldReady: { [weak self] in self?.focusSearch($0) },
            act: { [weak self] in self?.perform($0) })
        let controller = NSHostingController(rootView: view.clipShape(.rect(cornerRadius: 22)))
        controller.sizingOptions = []
        contentViewController = controller
        setContentSize(size)
        listHeight = size.height
    }

    // The floating browser draws its own header and needs a field editor
    // even though it has no native title bar.
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if composing, WorkspaceKeys.handles(event.keyCode) { return false }
        return handle(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    func present() {
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(changed(_:)),
                                  name: WorkspaceCoordinator.didChange, object: nil)
        if let host {
            notifications.addObserver(self, selector: #selector(hostClosing),
                                      name: NSWindow.willCloseNotification, object: host)
        }
        if let host {
            var box = frame
            box.origin.x = host.frame.midX - box.width / 2
            box.origin.y = host.frame.maxY - box.height - host.frame.height / 7
            setFrame(WindowState.Frame(box).onScreen(minimumSize: .zero), display: false)
        } else {
            center()
        }
        notifications.addObserver(self, selector: #selector(deactivated),
                                  name: NSApplication.didResignActiveNotification, object: NSApp)
        outsideClick = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, self.consumeOutsideClick(in: event.window) else { return event }
            return nil
        }
        makeKeyAndOrderFront(nil)
        if let search { focusSearch(search) }
        // Startup already has a read in flight, followed by an install
        // notification. Avoid racing it with an independent selection.
        if !coordinator.isStartingUp {
            Task { [coordinator] in await coordinator.refreshFromDisk() }
        }
    }

    func consumeOutsideClick(in target: NSWindow?) -> Bool {
        guard isVisible, sheetParent == nil, attachedSheet == nil, let target, target !== self,
            target.parent !== self, target.level <= level else { return false }
        dismiss()
        return true
    }

    private func focusSearch(_ field: NSSearchField) {
        search = field
        initialFirstResponder = field
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, self.search === field, field.window === self,
                !self.dismissed, self.selection.detail == nil, self.attachedSheet == nil,
                field.currentEditor() == nil else { return }
            self.makeFirstResponder(field)
        }
    }

    @objc private func changed(_ note: Notification) {
        guard note.object as? WorkspaceCoordinator === coordinator else { return }
        refresh()
    }

    func refresh(reset: Bool = false) {
        let items = coordinator.items(from: source)
        if reset { selection.reset(items) } else { selection.refresh(items) }
        fitDetails()
        selection.readOnly = !coordinator.snapshot.isWritable
        reviewMode = nil
        selection.footer = nil
        if let source, source.window === host, !source.isConfirmingWorkspaceClose {
            if let name = source.workspaceName {
                selection.footer = L10n.format("workspace.updateAction", name)
                reviewMode = .update
            } else {
                selection.footer = L10n.text("workspace.saveAction")
                reviewMode = .save
            }
        }
        checkStarts(items)
    }

    private func fitDetails() {
        guard listHeight > 0, attachedSheet == nil else { return }
        let height = selection.detail.map { item in
            min(listHeight, 104 + CGFloat(item.record.tabs.count) * 76)
        } ?? listHeight
        guard abs(contentLayoutRect.height - height) > 1 else { return }
        let top = frame.maxY
        setContentSize(NSSize(width: contentLayoutRect.width, height: height))
        if sheetParent == nil { setFrameTopLeftPoint(NSPoint(x: frame.minX, y: top)) }
    }

    private func checkStarts(_ items: [WorkspaceItem]) {
        // Only cold opens need a directory hint. Closing a live window
        // can change the set to check without changing the saved file.
        var starts = [UUID: [String]]()
        for item in items where item.action == .open {
            starts[item.id] = item.record.panes.compactMap { $0.start.kind == .local ? $0.start.directory : nil }
        }
        guard checkedStarts != starts else { return }
        checkedStarts = starts
        pathCheck?.cancel()
        selection.unavailable = []
        let paths = Set(starts.values.joined())
        guard !paths.isEmpty else { return }
        pathCheck = Task { [weak self, starts] in
            let probe = await WorkspaceReview.probeAsync(paths)
            guard !Task.isCancelled else { return }
            self?.selection.unavailable = WorkspaceReview.unavailableIDs(starts: starts, probe: probe)
        }
    }

    func perform(_ action: Intent) {
        guard !dismissed, attachedSheet == nil else { return }
        switch action {
        case .select(let row):
            guard coordinator.accepts(row, from: source) else { refresh(); return }
            dismiss()
            coordinator.choose(row, from: source)
        case .project(let row):
            guard coordinator.snapshot[row.id] == row.record else { refresh(); return }
            dismiss()
            (NSApp.delegate as? AppDelegate)?.showRemoteProjects(for: row.id)
        case .inspect(let row):
            guard coordinator.snapshot[row.id] == row.record else { refresh(); return }
            defer { fitDetails() }
            selection.highlight(row.id)
            selection.inspecting = row.id
        case .reuse(let row): presentMapping(row, relocating: false)
        case .relocate(let row): presentMapping(row, relocating: true)
        case .rename(let row):
            WorkspaceManagement.rename(row, using: coordinator, in: self)
        case .remove(let row):
            WorkspaceManagement.remove(row, using: coordinator, in: self)
        case .back:
            selection.inspecting = nil
            fitDetails()
        case .review:
            guard let source, source.window === host, let reviewMode, !selection.readOnly else { return }
            dismiss()
            coordinator.review(source, mode: reviewMode)
        case .create:
            guard !selection.readOnly else { return }
            let origin = host
            let windowSource = source
            dismiss(restore: false)
            (NSApp.delegate as? AppDelegate)?.presentNewWorkspace(over: origin, source: windowSource)
        case .dismiss:
            dismiss()
        }
    }

    @objc private func deactivated() {
        guard sheetParent == nil, attachedSheet == nil else { return }
        dismiss(restore: false)
    }

    @objc private func hostClosing() { dismiss(restore: false) }

    func dismiss(restore: Bool = true) {
        guard !dismissed else { return }
        if let sheetParent { sheetParent.endSheet(self) } else { orderOut(nil) }
        finish()
        guard restore, let host, host.isVisible else { return }
        host.makeKeyAndOrderFront(nil)
        if let priorFocus, priorFocus !== host.firstResponder,
            let view = priorFocus as? NSView, view.window === host {
            host.makeFirstResponder(view)
        }
    }

    private func finish() {
        guard !dismissed else { return }
        dismissed = true
        NotificationCenter.default.removeObserver(self, name: WorkspaceCoordinator.didChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: host)
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: NSApp)
        pathCheck?.cancel()
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        outsideClick = nil
        didDismiss?()
        didDismiss = nil
    }

    func windowWillClose(_ notification: Notification) {
        finish()
    }

    isolated deinit {
        pathCheck?.cancel()
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        NotificationCenter.default.removeObserver(self)
    }

    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isKeyWindow, self.sheetParent == nil, self.attachedSheet == nil,
                !self.dismissed, !self.isSheet else { return }
            self.dismiss(restore: false)
        }
    }
}
