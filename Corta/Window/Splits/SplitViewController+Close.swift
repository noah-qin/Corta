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

extension SplitViewController {

    /// ⌘W closes the focused pane; with one pane left it closes the tab,
    /// and the last tab is the window's own close.
    @objc func performClose(_ sender: Any?) {
        splitTransition.finish()
        guard hasMultiplePanes, let focusedPane else {
            // The tab or the window asks for confirmation; asking here would
            // ask twice.
            performCloseTab(sender)
            return
        }
        guard view.window?.attachedSheet == nil else { return }
        confirmClose(
            of: focusedPane.hasSessionRequiringCloseConfirmation ? [focusedPane] : [],
            scope: L10n.text("close.scope.pane"), in: view.window
        ) { [weak self, weak focusedPane] confirmed in
            // The pane may have exited while the sheet was up, or its sibling
            // may have, leaving it the last: then it is the window that closes.
            guard confirmed, let self, let focusedPane, self.panes.contains(focusedPane) else { return }
            guard self.hasMultiplePanes else {
                self.closeTabWithoutAsking()
                return
            }
            self.closePane(focusedPane)
        }
    }

    func closePane(_ pane: TerminalPaneViewController) {
        splitTransition.finish()
        // Finishing an earlier close may already have removed this pane.
        guard pane.parent === self, !pane.didTeardown else { return }
        guard hasMultiplePanes else {
            lastClosedPane = nil
            closeTabWithoutAsking()
            return
        }
        // Out of zoom whichever pane closes: the tree changes under the
        // zoomed pane's saved slot otherwise, and unzooming put it back into
        // a node that was no longer there.
        unzoomIfZoomed()
        noteClosing(pane)
        pane.teardown()
        guard let node = pane.view.superview as? NSSplitView,
            let sibling = node.subviews.first(where: { $0 !== pane.view }),
            isSelectedTab, view.window?.isVisible == true, !view.inLiveResize,
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            finishClosingPane(pane)
            return
        }
        // The last neighbour going, the survivor loses its header now (#527):
        // the grid it is resized to under the animation is then the one it
        // keeps, not one a row short that grows again when the pane is gone.
        if panes.count == 2 {
            for survivor in panes where survivor !== pane { survivor.showsHeader = false }
        }
        view.layoutSubtreeIfNeeded()
        let first = node.subviews[0]
        let start = node.isVertical ? first.frame.width : first.frame.height
        let axis = node.isVertical ? node.bounds.width : node.bounds.height
        let end = first === pane.view ? 0 : axis
        // Only this disappearing node may pass the normal pane minimums.
        node.delegate = nil
        if let target = panes.first(where: {
            $0.view === sibling || $0.view.isDescendant(of: sibling)
        }) { takeFocus(target) }
        prepareClosingGrid(node: node, start: start, end: end, closing: pane)
        splitTransition.start(node: node, from: start, to: end, collapsing: true) { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.finishClosingPane(pane)
        }
    }

    private func finishClosingPane(_ pane: TerminalPaneViewController) {
        guard pane.parent === self else { return }
        let survivingSubtree = tree.close(leaf: pane.view)
        pane.removeFromParent()
        installRoot()
        updateWindowMinSize()
        balancePanesIfConfigured()
        view.layoutSubtreeIfNeeded()
        for child in panes { child.resizeSessionToFitView(coalesce: false) }
        if let focusedPane, focusedPane.parent === self {
            // A click during the animation already chose the next responder.
            takeFocus(focusedPane)
        } else if let subtree = survivingSubtree, let target = panes.first(where: {
            $0.view === subtree || $0.view.isDescendant(of: subtree)
        }) {
            takeFocus(target)
        } else {
            invalidateRemainingPanes()
        }
        noteLayoutChanged()
        (view.window?.windowController as? TerminalWindowController)?.refreshTabTitle()
    }

    /// Closes this tab, asking first when something runs in it.
    func performCloseTab(_ sender: Any?) {
        if let tab, let controller = tab.controller {
            controller.performCloseTab(tab, sender: sender)
        } else {
            view.window?.performClose(sender)
        }
    }

    /// Closes this tab; the caller already asked.
    func closeTabWithoutAsking() {
        if let tab, let controller = tab.controller {
            controller.closeTab(tab)
        } else {
            view.window?.close()
        }
    }

    private func invalidateRemainingPanes() {
        for pane in panes { pane.invalidateDisplay() }
    }

    /// Whole-window teardown for closes that bypass `closePane` (red button,
    /// tab close, ⌘Q). Idempotent per pane.
    func teardown() {
        splitTransition.finish()
        systemStatusBar.stop()
        for pane in panes { pane.teardown() }
    }

}
