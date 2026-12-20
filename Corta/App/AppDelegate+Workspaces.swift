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

extension TerminalCommand {
    static let workspaceSaveCommands: [Self] = [.saveWorkspace, .updateWorkspace, .saveWorkspaceAs]
    static let workspaceCommands: [Self] = [
        .switchWorkspace, .previousWorkspace, .saveWorkspace, .updateWorkspace, .saveWorkspaceAs, .manageWorkspaces,
    ]
}

extension AppDelegate {
    @objc func switchWorkspace(_ sender: Any?) {
        browseWorkspaces(over: NSApp.keyWindow)
    }

    @objc func manageWorkspaces(_ sender: Any?) {
        browseWorkspaces(over: NSApp.keyWindow, managing: true)
    }

    @objc func previousWorkspace(_ sender: Any?) {
        let current = NSApp.keyWindow?.windowController as? TerminalWindowController
        guard let id = workspaces.previous(from: current) else { return }
        workspaces.focusOpen(id)
    }

    @objc func saveWorkspace(_ sender: Any?) { reviewWorkspace(.save) }
    @objc func updateWorkspace(_ sender: Any?) { reviewWorkspace(.update) }
    @objc func saveWorkspaceAs(_ sender: Any?) { reviewWorkspace(.saveAs) }

    private func reviewWorkspace(_ mode: WorkspaceReview.Mode) {
        guard let source = NSApp.keyWindow?.windowController as? TerminalWindowController else { return }
        workspaces.review(source, mode: mode)
    }

    /// Menu validation and palette validation share the same tests. The
    /// palette passes the window that opened it, not its own floating panel.
    func workspaceAvailability(_ action: Selector?, in window: NSWindow?) -> Bool? {
        let source = window?.windowController as? TerminalWindowController
        switch action {
        case #selector(switchWorkspace(_:)), #selector(manageWorkspaces(_:)):
            return window?.attachedSheet == nil && !(window is WorkspaceBrowser)
        case #selector(findInWorkspace(_:)):
            guard let source else { return false }
            return LiveWorkspaceSearch(source) != nil
        case #selector(previousWorkspace(_:)):
            return workspaces.previous(from: source) != nil
        case #selector(saveWorkspace(_:)), #selector(updateWorkspace(_:)), #selector(saveWorkspaceAs(_:)):
            guard let source, !source.busyForMerge, window?.isVisible == true else { return false }
            return (source.workspaceID == nil) == (action == #selector(saveWorkspace(_:)))
        default: return nil
        }
    }

    func rebuildOpenWorkspaces(_ menu: NSMenu) {
        for item in menu.items where item.action == #selector(chooseOpenWorkspace(_:)) {
            menu.removeItem(item)
        }
        let source = NSApp.keyWindow?.windowController as? TerminalWindowController
        let rows = workspaces.items(from: source).filter { $0.action.isLive }
        for (index, row) in rows.enumerated() {
            let item = NSMenuItem(title: row.record.name, action: #selector(chooseOpenWorkspace(_:)), keyEquivalent: "")
            item.target = self
            item.state = row.action == .current ? .on : .off
            item.representedObject = row
            item.toolTip = row.action.title
            item.setAccessibilityLabel(row.label(unavailable: false))
            menu.insertItem(item, at: min(index + 2, menu.numberOfItems))
        }
    }

    @objc func chooseOpenWorkspace(_ sender: NSMenuItem) {
        guard let row = sender.representedObject as? WorkspaceItem, row.action.isLive else { return }
        let source = NSApp.keyWindow?.windowController as? TerminalWindowController
        workspaces.choose(row, from: source)
    }

    func hideWorkspaceFileItems(in menu: NSMenu) {
        for item in menu.items {
            guard TerminalCommand.workspaceSaveCommands.contains(where: { item.action == $0.action })
            else { continue }
            item.isHidden = workspaceAvailability(item.action, in: NSApp.keyWindow) != true
        }
    }
}
