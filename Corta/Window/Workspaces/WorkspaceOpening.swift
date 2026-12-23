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

/// A saved size is a preference. Every tab must fit on the display before
/// any shell starts, including those in the tabs initially behind it.
struct WorkspaceGeometry {
    struct Problem: Equatable {
        let tabIndex: Int
        let title: String
        let minimum: CGSize
    }

    let frame: CGRect
    let problems: [Problem]

    init(
        _ record: Workspace, visible: CGRect, cell: CGSize, chrome: CGFloat, statusBar: CGFloat
    ) {
        var required = WindowState.Frame.minimumSize
        var problems = [Problem]()
        for (index, tab) in record.tabs.enumerated() {
            let leaf = TerminalPaneViewController.minimumSize(cell: cell, header: tab.layout.panes.count > 1)
            let size = Self.minimum(tab.layout, leaf: leaf)
            let minimum = CGSize(
                width: ceil(size.width + PaneSurfaceView.margin * 2),
                height: ceil(size.height + PaneSurfaceView.margin * 2 + chrome + statusBar))
            required.width = max(required.width, minimum.width)
            required.height = max(required.height, minimum.height)
            if minimum.width > visible.width || minimum.height > visible.height {
                problems.append(Problem(tabIndex: index, title: tab.displayName(index: index), minimum: minimum))
            }
        }
        self.problems = problems
        // Saved size is the window's full-size content view, which includes
        // the unified toolbar. That is the same rectangle as the window frame.
        let width = min(visible.width, max(required.width, record.size.width))
        let height = min(visible.height, max(required.height, record.size.height))
        frame = CGRect(
            x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    }

    private static func minimum(_ layout: WorkspaceLayout, leaf: CGSize) -> CGSize {
        switch layout {
        case .pane: return leaf
        case .split(let vertical, _, let first, let second):
            let left = minimum(first, leaf: leaf)
            let right = minimum(second, leaf: leaf)
            let gap = PaneSurfaceView.gap
            return vertical
                ? CGSize(width: left.width + right.width + gap, height: max(left.height, right.height))
                : CGSize(width: max(left.width, right.width), height: left.height + right.height + gap)
        }
    }

    init(_ record: Workspace, on screen: NSScreen) {
        let config = ConfigurationStore.shared.configuration
        let style = FontStyle(config)
        let font = style.font(ofSize: Configuration.fontSizeRange.clamped(config.fontSize))
        let metrics = CellMetrics(font: font, scale: screen.backingScaleFactor, lineSpacing: style.options.lineSpacing)
        self.init(
            record, visible: screen.visibleFrame, cell: CGSize(width: metrics.cellWidth, height: metrics.cellHeight),
            chrome: Self.toolbarHeight, statusBar: config.statusBar ? SystemStatusBar.height : 0)
    }

    private static var cachedToolbarHeight: CGFloat?

    private static var toolbarHeight: CGFloat {
        if let cachedToolbarHeight { return cachedToolbarHeight }
        // Measure the same compact toolbar even with no terminal window, no
        // key window or a full-screen source whose toolbar is hidden.
        let probe = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: TerminalWindowController.styleMask, backing: .buffered, defer: true)
        probe.isReleasedWhenClosed = false
        probe.tabbingMode = .disallowed
        probe.toolbarStyle = .unifiedCompact
        probe.toolbar = NSToolbar()
        probe.toolbar?.displayMode = .iconOnly
        probe.contentView?.layoutSubtreeIfNeeded()
        let height = max(TerminalLayout.titlebarHeight, probe.frame.height - probe.contentLayoutRect.height)
        cachedToolbarHeight = height
        return height
    }
}

extension WorkspaceTab {
    func displayName(index: Int) -> String {
        customTitle ?? L10n.format("workspace.tab", index + 1)
    }
}

extension Workspace {
    /// A one-way projection for the existing split builder. Only this
    /// in-memory projection can start the saved local directories.
    func manualStates(frame: CGRect) -> [WindowState] {
        tabs.enumerated().map { index, tab in
            var state = WindowState(
                frame: .init(frame), layout: tab.layout.manualLayout, isSelectedTab: index == selectedTabIndex)
            state.workspaceID = id
            state.workspaceTabID = tab.id
            state.customTabTitle = tab.customTitle
            return state
        }
    }
}

extension AppDelegate {
    func configureWorkspaceOpen() {
        workspaces.didInstall = { [weak self] hasRecords in
            for controller in self?.terminalWindowControllers ?? [] {
                controller.updateWorkspaceToolbar(hasRecords: hasRecords)
            }
        }
        workspaces.present = { [weak self] record, request in
            self?.verifyWorkspace(record, request: request)
        }
    }

    /// A later read must never start a removed layout, or start an edited
    /// layout on the strength of a confirmation for another revision.
    private func verifyWorkspace(_ record: Workspace, request: WorkspaceCoordinator.Request) {
        let before = workspaces.snapshot
        let store = workspaces.store
        WorkspaceStore.writeQueue.async { [weak self] in
            let latest = store.load()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.workspaces.isCurrent(request) else { return }
                if before == self.workspaces.snapshot, latest.isWritable, latest != before {
                    self.workspaces.install(latest)
                }
                guard latest[record.id] == record, self.workspaces.snapshot[record.id] == record else {
                    self.workspaces.complete(request, with: nil)
                    let alert = NSAlert()
                    alert.messageText = L10n.format("workspace.cannotOpen", WorkspaceAlert.inlineName(record.name))
                    WorkspaceAlert.showFullNameIfNeeded(record.name, in: alert)
                    alert.informativeText = L10n.text(
                        latest.isWritable ? "workspace.layoutChanged" : "workspace.readOnly")
                    alert.present(for: NSApp.keyWindow) { _ in }
                    return
                }
                self.openWorkspace(record, request: request)
            }
        }
    }

    func openWorkspace(_ record: Workspace, request: WorkspaceCoordinator.Request) {
        guard workspaces.isCurrent(request) else {
            workspaces.complete(request, with: nil)
            return
        }
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main else {
            workspaces.complete(request, with: nil)
            presentOpenFailure(record)
            return
        }
        let geometry = WorkspaceGeometry(record, on: screen)
        guard geometry.problems.isEmpty else {
            presentTooLarge(record, problems: geometry.problems, request: request)
            return
        }
        let states = record.manualStates(frame: geometry.frame)
        guard let first = states.first else {
            workspaces.complete(request, with: nil)
            presentOpenFailure(record)
            return
        }
        let controller = makeWindowController(setup: .init(restore: first, deferRestoredShellSpawn: true))
        controller.restoreTabs(states.dropFirst(), selectedIndex: record.selectedTabIndex)
        guard workspaces.complete(request, with: controller) else {
            controller.window?.close()
            return
        }
        isClampingWorkspaceFrame = true
        defer { isClampingWorkspaceFrame = false }
        controller.window?.setFrame(geometry.frame, display: false)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        noteSessionStateChanged()
    }

    private func presentOpenFailure(_ record: Workspace) {
        let alert = NSAlert()
        alert.messageText = L10n.format("workspace.cannotOpen", WorkspaceAlert.inlineName(record.name))
        WorkspaceAlert.showFullNameIfNeeded(record.name, in: alert)
        alert.informativeText = L10n.text("workspace.openFailed")
        alert.present(for: NSApp.keyWindow) { _ in }
    }

    private func presentTooLarge(
        _ record: Workspace, problems: [WorkspaceGeometry.Problem], request: WorkspaceCoordinator.Request
    ) {
        let alert = WorkspaceAlert.oversized(problems)
        alert.present(for: NSApp.keyWindow) { [weak self] response in
            guard let self, self.workspaces.isCurrent(request) else { return }
            if response == .alertFirstButtonReturn {
                DispatchQueue.main.async { [weak self] in self?.verifyWorkspace(record, request: request) }
            } else {
                self.workspaces.cancel(record.id)
            }
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        isClampingWorkspaceFrame = true
        defer { isClampingWorkspaceFrame = false }
        for controller in terminalWindowControllers where controller.workspaceID != nil {
            guard let window = controller.window, !window.styleMask.contains(.fullScreen) else { continue }
            let next = WindowState.Frame(window.frame).onScreen(minimumSize: .zero)
            guard next != window.frame else { continue }
            window.contentMinSize = NSSize(
                width: min(window.contentMinSize.width, next.width),
                height: min(window.contentMinSize.height, next.height))
            window.setFrame(next, display: true)
        }
    }
}
