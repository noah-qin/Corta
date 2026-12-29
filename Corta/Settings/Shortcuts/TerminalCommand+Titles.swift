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

import Foundation

nonisolated extension TerminalCommand {
    /// What the menus and the palette call it.
    var title: String { localizedTitle { L10n.text($0) } }

    func localizedTitle(_ lookup: (String) -> String) -> String {
        let key = titleKey
        let value = lookup(key)
        if key == "command.selectTab" { return String(format: value, tabNumber ?? 0) }
        return value
    }

    private var titleKey: String {
        switch self {
        case .newWindow: return "command.newWindow"
        case .newPrivateWindow: return "privacy.newWindow"
        case .quickJump: return "jump.action"
        case .importTerminalSettings: return "migration.open"
        case .undoTerminalImport: return "migration.undo"
        case .showFontDiagnostics: return "font.check"
        case .toggleKeyboardCopy: return "keyboardCopy.action"
        case .reuseArgument: return "arguments.action"
        case .manageSimulatorPermissions: return "privacy.simulator"
        case .manageEnvironments: return "environment.manage"
        case .newTab: return "command.newTab"
        case .switchWorkspace: return "workspace.switchAction"
        case .previousWorkspace: return "workspace.previousAction"
        case .newWorkspace: return "workspace.newAction"
        case .saveWorkspace: return "workspace.saveAction"
        case .saveWorkspaceAs: return "workspace.saveAsTitle"
        case .manageWorkspaces: return "workspace.manageAction"
        case .remoteProjects: return "project.command"
        case .previousTab: return "command.previousTab"
        case .nextTab: return "command.nextTab"
        case .renameTab: return "command.renameTab"
        case .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5, .selectTab6,
            .selectTab7, .selectTab8:
            return "command.selectTab"
        case .selectLastTab: return "command.selectLastTab"
        case .close: return "command.close"
        case .closeWindow: return "menu.closeWindow"
        case .splitRight: return "command.splitRight"
        case .splitDown: return "command.splitDown"
        case .splitBestFit: return "command.splitBestFit"
        case .focusLeft: return "command.focusLeft"
        case .focusRight: return "command.focusRight"
        case .focusUp: return "command.focusUp"
        case .focusDown: return "command.focusDown"
        case .recentFailures: return "failure.action"
        case .findInWorkspace: return "workspaceFind.action"
        case .nextWaitingPane: return "command.nextWaitingPane"
        case .growPaneHorizontally: return "command.growPaneHorizontally"
        case .shrinkPaneHorizontally: return "command.shrinkPaneHorizontally"
        case .growPaneVertically: return "command.growPaneVertically"
        case .shrinkPaneVertically: return "command.shrinkPaneVertically"
        case .equalizePanes: return "command.equalizePanes"
        case .movePaneLeft, .movePaneRight, .movePaneUp, .movePaneDown, .swapPaneLeft, .swapPaneRight,
            .swapPaneUp, .swapPaneDown, .movePaneToNewTab, .movePaneToPreviousTab, .movePaneToNextTab:
            return paneMoveTitleKey
        case .zoomPane: return "command.zoomPane"
        case .reopenClosedPane: return "command.reopenClosedPane"
        case .increaseFontSize: return "command.increaseFontSize"
        case .decreaseFontSize: return "command.decreaseFontSize"
        case .resetFontSize: return "command.resetFontSize"
        case .find: return "command.find"
        case .copy: return "common.copy"
        case .paste: return "common.paste"
        case .composeText: return "command.composeText"
        case .selectAll: return "common.selectAll"
        case .scrollPageUp: return "command.scrollPageUp"
        case .scrollPageDown: return "command.scrollPageDown"
        case .scrollToTop: return "command.scrollToTop"
        case .scrollToBottom: return "command.scrollToBottom"
        case .previousCommand: return "command.previousCommand"
        case .nextCommand: return "command.nextCommand"
        case .previousFailedCommand: return "command.previousFailedCommand"
        case .nextFailedCommand: return "command.nextFailedCommand"
        case .copyLastCommandOutput: return "command.copyLastCommandOutput"
        case .sendSelectionToAgent: return "command.sendSelectionToAgent"
        case .sendCommandOutputToAgent: return "command.sendCommandOutputToAgent"
        case .snapshotRunningCommandOutput:
            return "command.snapshotRunningCommandOutput"
        case .exportCommandOutput: return "command.exportCommandOutput"
        case .openFileReferenceInCommand:
            return "command.openFileReferenceInCommand"
        case .revealWorkingDirectory: return "command.revealWorkingDirectory"
        case .copyWorkingDirectoryPath: return "command.copyWorkingDirectoryPath"
        case .changeDirectoryToParent: return "command.changeDirectoryToParent"
        case .changeDirectoryToProjectRoot:
            return "command.changeDirectoryToProjectRoot"
        case .openParentDirectoryInNewPane:
            return "command.openParentDirectoryInNewPane"
        case .openProjectRootInNewPane:
            return "command.openProjectRootInNewPane"
        case .searchCommandHistory: return "command.searchCommandHistory"
        case .exportText: return "command.exportText"
        case .clearScreen: return "command.clearScreen"
        case .clearHistory: return "command.clearHistory"
        case .resetTerminal: return "command.resetTerminal"
        case .reconnectRemote: return "command.reconnectRemote"
        case .killAndReconnectRemote: return "command.killAndReconnectRemote"
        case .browseRemoteFiles: return "command.browseRemoteFiles"
        case .secureKeyboardEntry: return "command.secureKeyboardEntry"
        case .settings: return "command.settings"
        case .commandPalette: return "command.commandPalette"
        }
    }
}
