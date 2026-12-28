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

import Cocoa
import CortaTerminal

/// Split tree ↔ `PaneLayout`. Capture walks the view hierarchy, which is
/// the tree. Restore replays ⌘D's `splitFocusedPane` rather than a second
/// builder that could disagree on dividers, winsize and focus.
extension SplitViewController {
    // MARK: - Capture

    func windowState(frame: NSRect) -> WindowState? {
        // While zoomed the hierarchy holds one pane and the tree is incomplete;
        // save the layout recorded at zoom, or the splits are lost on disk.
        // Tab group, index and selection are the window controller's to fill
        // in (`TerminalWindowController.restorableStates`).
        if let zoomed = layoutBeforeZoom {
            // Only geometry is frozen. A card may have resolved, a session
            // changed directory or an explicit save assigned IDs meanwhile.
            var panes = panesInLayoutOrder.makeIterator()
            let current = zoomed.mapPanes { original in
                guard let pane = panes.next() else { return original }
                return pane.capturedLeaf(focused: pane === focusedPane)
            }
            return WindowState(frame: WindowState.Frame(frame), layout: current)
        }
        guard let root = layoutRoot else { return nil }
        return WindowState(frame: WindowState.Frame(frame), layout: layout(of: root))
    }

    /// Pure geometry without locking terminal sessions or querying processes.
    var workspaceShape: WorkspaceShape? {
        if let zoomed = layoutBeforeZoom { return WorkspaceShape(zoomed) }
        guard let root = layoutRoot else { return nil }
        return shape(of: root)
    }

    private func shape(of subtree: NSView) -> WorkspaceShape {
        guard let split = subtree as? NSSplitView, split.subviews.count == 2 else {
            return .leaf
        }
        let axis = split.isVertical ? split.bounds.width : split.bounds.height
        let first = split.subviews[0].frame
        let extent = split.isVertical ? first.width : first.height
        return .split(
            split.isVertical,
            axis > 0 ? Double(extent / axis) : 0.5,
            shape(of: split.subviews[0]),
            shape(of: split.subviews[1]))
    }

    private func layout(of subtree: NSView) -> PaneLayout {
        guard let split = subtree as? NSSplitView, split.subviews.count == 2 else {
            let pane = pane(forView: subtree)
            // A pane that never spawned — a restored connection's panel — has
            // no session to read a directory from; the one it was created
            // with keeps the saved directory across another quit (`#519`).
            return pane?.capturedLeaf(focused: pane === focusedPane) ?? .pane(directory: nil)
        }
        let axis = split.isVertical ? split.bounds.width : split.bounds.height
        let first = split.subviews[0].frame
        let extent = split.isVertical ? first.width : first.height
        return .split(
            vertical: split.isVertical,
            // A zero axis would save NaN, which JSON can't encode.
            position: axis > 0 ? Double(extent / axis) : 0.5,
            first: layout(of: split.subviews[0]),
            second: layout(of: split.subviews[1]))
    }

    private func pane(forView view: NSView) -> TerminalPaneViewController? {
        panes.first { $0.view === view }
    }

    // MARK: - Restore

    /// Rebuilds `layout` around the root pane, already spawned in
    /// `firstDirectory`. Called once the window has settled, so splits have
    /// real frames.
    func restore(layout: PaneLayout) {
        guard let root = focusedPane else { return }
        var focusTarget: TerminalPaneViewController?
        isRestoringLayout = true
        rebuild(layout, at: root, focusTarget: &focusTarget)
        isRestoringLayout = false
        updatePaneHeaders()
        updateWindowMinSize()
        view.layoutSubtreeIfNeeded()
        applyDividerPositions(layout, subtree: view.subviews.first)
        view.layoutSubtreeIfNeeded()
        noteRestoredDividers()
        for pane in panes {
            pane.resizeSessionToFitView()
            pane.endLiveResize()
        }
        // The saved focused pane, else the first.
        takeFocus(focusTarget ?? root)
        for pane in panes {
            if pane.pendingWorkspaceStart != nil { pane.workspaceRecovery.card?.refreshLocation() }
            pane.focus.applyAppearance()
            pane.paneHeader.refresh()
        }
    }

    /// Resolved against the current config; a vanished preset degrades to
    /// directory-only.
    func resolvedPreset(named name: String?) -> Preset? {
        guard let name else { return nil }
        return ConfigurationStore.shared.configuration.presets.first { $0.name == name }
    }

    private func rebuild(
        _ node: PaneLayout, at pane: TerminalPaneViewController, focusTarget: inout TerminalPaneViewController?
    ) {
        switch node {
        case .pane(_, _, let isFocused, _, _):
            if isFocused { focusTarget = pane }
        case .split(let vertical, _, let first, let second):
            focusedPane = pane
            splitFocusedPane(
                orientation: vertical ? .columns : .rows,
                workingDirectory: second.firstDirectory,
                preset: second.firstWorkspaceSlot?.pending == nil ? resolvedPreset(named: second.firstPresetName) : nil,
                remote: second.firstRemote, workspace: second.firstWorkspaceSlot)
            guard let created = focusedPane, created !== pane else { return }
            rebuild(first, at: pane, focusTarget: &focusTarget)
            rebuild(second, at: created, focusTarget: &focusTarget)
        }
    }

    /// Re-applies dividers when leaving zoom, where AppKit re-halved the split
    /// the pane left.
    func reapplyDividerPositions(_ layout: PaneLayout) {
        view.layoutSubtreeIfNeeded()
        applyDividerPositions(layout, subtree: layoutRoot)
        view.layoutSubtreeIfNeeded()
    }

    /// Dividers go last, after the tree lays out: each split re-halves what
    /// it touches.
    /// Parent first: a child's split is a share of the size its parent gives
    /// it. Each divider is kept where both sides fit their panes' minimum, so
    /// a layout saved crushed — or restored into a smaller window — comes
    /// back usable.
    private func applyDividerPositions(_ node: PaneLayout, subtree: NSView?) {
        guard case .split(_, let position, let first, let second) = node,
            let split = subtree as? NSSplitView, split.subviews.count == 2
        else { return }
        let axis = split.isVertical ? split.bounds.width : split.bounds.height
        if axis > 0 {
            let room = axis - split.dividerThickness
            let low = minimumExtent(of: split.subviews[0], vertical: split.isVertical)
            let high = room - minimumExtent(of: split.subviews[1], vertical: split.isVertical)
            let saved = axis * CGFloat(position)
            split.setPosition(low <= high ? min(max(saved, low), high) : room / 2, ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
        }
        applyDividerPositions(first, subtree: split.subviews[0])
        applyDividerPositions(second, subtree: split.subviews[1])
    }

    /// The least a subtree can be along one axis: its panes' minimum sizes,
    /// summed across splits on that axis.
    func minimumExtent(of subtree: NSView, vertical: Bool) -> CGFloat {
        if let split = subtree as? NSSplitView, split.subviews.count == 2 {
            let first = minimumExtent(of: split.subviews[0], vertical: vertical)
            let second = minimumExtent(of: split.subviews[1], vertical: vertical)
            return split.isVertical == vertical ? first + second + split.dividerThickness : max(first, second)
        }
        guard let pane = pane(forView: subtree) else { return 0 }
        let size = pane.minimumContentSize
        return vertical ? size.width : size.height
    }
}

extension TerminalWindowController {
    func restoreTabs(_ states: ArraySlice<WindowState>, selectedIndex: Int?) {
        isRestoringTabs = true
        for state in states {
            addTab(setup: SplitViewController.Setup(
                restore: state, directoriesChecked: true, deferRestoredShellSpawn: true), select: false)
        }
        for tab in tabs { tab.split.applyPendingRestore() }
        if let selectedIndex, tabs.indices.contains(selectedIndex), tabs.count > 1 {
            selectTab(tabs[selectedIndex])
        }
        isRestoringTabs = false
        refreshTabStrip()
    }
}

extension TerminalWindowController {
    /// Read at quit and on every window close: one state per tab, grouped
    /// by a window identity when there is more than one.
    var restorableStates: [WindowState] {
        guard !isPrivate, let window else { return [] }
        let group = tabs.count > 1 ? (tabs.first?.id ?? UUID().uuidString) : nil
        return tabs.enumerated().compactMap { index, tab in
            guard !tab.split.panes.contains(where: \.isPrivate) else { return nil }
            var state = tab.split.windowState(frame: window.frame)
            state?.id = tab.id
            state?.workspaceID = workspaceID
            state?.workspaceTabID = workspaceID == nil ? nil : tab.workspaceTabID
            state?.workspaceImport = tab.isWorkspaceImport ? true : nil
            state?.customTabTitle = tab.customTitle
            state?.tabGroupID = group
            state?.tabIndex = group == nil ? nil : index
            state?.isSelectedTab = tab === selectedTab
            return state
        }
    }
}

extension SplitViewController {
    /// The split tree, never whatever is on screen.
    var layoutRoot: NSView? { tree?.root }

    var isPaneZoomed: Bool { zoomedPane != nil }
}
