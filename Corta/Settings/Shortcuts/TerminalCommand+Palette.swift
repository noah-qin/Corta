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

nonisolated extension TerminalCommand {
    /// Which group the command palette lists it under.
    ///
    /// Thirty commands in one flat list is thirty things to read before
    /// finding the one you want; grouped, it is five short lists whose
    /// headings say which one to read. The grouping is the one the menu bar
    /// already uses, so the palette teaches where a command lives rather than
    /// replacing that knowledge.
    var category: CommandCategory {
        switch self {
        case .recentFailures, .findInWorkspace: return .window
        case .newPrivateWindow, .quickJump: return .window
        case .importTerminalSettings, .undoTerminalImport: return .app
        case .showFontDiagnostics: return .view
        case .toggleKeyboardCopy, .reuseArgument: return .edit
        case .manageSimulatorPermissions, .manageEnvironments: return .terminal
        case .newWindow, .newTab, .previousTab, .nextTab, .renameTab, .close, .closeWindow, .selectTab1,
            .selectTab2, .selectTab3, .selectTab4, .selectTab5, .selectTab6, .selectTab7,
            .selectTab8, .selectLastTab, .switchWorkspace, .previousWorkspace, .newWorkspace, .saveWorkspace,
            .saveWorkspaceAs, .manageWorkspaces, .remoteProjects:
            return .window
        case .splitRight, .splitDown, .focusLeft, .focusRight, .focusUp, .focusDown, .nextWaitingPane,
            .growPaneHorizontally, .shrinkPaneHorizontally, .growPaneVertically,
            .shrinkPaneVertically, .equalizePanes, .zoomPane, .reopenClosedPane, .movePaneLeft,
            .movePaneRight, .movePaneUp, .movePaneDown, .swapPaneLeft, .swapPaneRight, .swapPaneUp,
            .swapPaneDown, .movePaneToNewTab, .movePaneToPreviousTab, .movePaneToNextTab, .splitBestFit:
            return .panes
        case .increaseFontSize, .decreaseFontSize, .resetFontSize, .scrollPageUp,
            .scrollPageDown, .scrollToTop, .scrollToBottom, .previousCommand, .nextCommand,
            .previousFailedCommand, .nextFailedCommand, .copyLastCommandOutput,
            .sendSelectionToAgent, .sendCommandOutputToAgent,
            .snapshotRunningCommandOutput, .exportCommandOutput, .openFileReferenceInCommand,
            .revealWorkingDirectory, .copyWorkingDirectoryPath, .changeDirectoryToParent,
            .changeDirectoryToProjectRoot, .openParentDirectoryInNewPane,
            .openProjectRootInNewPane, .searchCommandHistory:
            return .view
        case .clearScreen, .clearHistory, .resetTerminal, .reconnectRemote, .killAndReconnectRemote,
            .browseRemoteFiles, .secureKeyboardEntry:
            return .terminal
        case .find, .copy, .paste, .composeText, .selectAll, .exportText: return .edit
        case .settings, .commandPalette: return .app
        }
    }

    /// Whether the palette lists it: a command its setting has turned off would
    /// only beep.
    @MainActor var isOfferedInPalette: Bool {
        self != .splitBestFit || ConfigurationStore.shared.configuration.bestFitSplit
    }

    /// Where the command sits inside its group before any search or recency
    /// reordering: lower comes first. Ordered by how often a command is
    /// reached for, not alphabetically — an alphabetical list puts "Actual
    /// Size" above "Split Pane Right", which is not the order anybody wants.
    var paletteRank: Int {
        switch self {
        case .newTab: return 0
        case .newWindow: return 1
        case .newPrivateWindow: return 22
        case .quickJump: return 25
        case .importTerminalSettings: return 2
        case .undoTerminalImport: return 3
        case .showFontDiagnostics: return 30
        case .toggleKeyboardCopy: return 6
        case .reuseArgument: return 7
        case .manageSimulatorPermissions: return 7
        case .manageEnvironments: return 8
        case .close: return 2
        case .closeWindow: return 26
        case .switchWorkspace: return 3
        case .previousWorkspace: return 16
        case .newWorkspace: return 17
        case .saveWorkspace: return 18
        case .saveWorkspaceAs: return 19
        case .manageWorkspaces: return 20
        case .remoteProjects: return 21
        case .previousTab: return 4
        case .nextTab: return 5
        case .renameTab: return 6
        case .selectTab1, .selectTab2, .selectTab3, .selectTab4, .selectTab5, .selectTab6,
            .selectTab7, .selectTab8, .selectLastTab:
            return 6 + (tabNumber ?? 9)
        case .splitRight: return 0
        case .splitDown: return 1
        case .focusLeft: return 2
        case .focusRight: return 3
        case .focusUp: return 4
        case .focusDown: return 5
        case .recentFailures: return 23
        case .findInWorkspace: return 24
        case .nextWaitingPane: return 13
        case .zoomPane: return 6
        case .reopenClosedPane: return 7
        case .equalizePanes: return 8
        case .growPaneHorizontally: return 9
        case .shrinkPaneHorizontally: return 10
        case .growPaneVertically: return 11
        case .shrinkPaneVertically: return 12
        case .movePaneLeft: return 14
        case .movePaneRight: return 15
        case .movePaneUp: return 16
        case .movePaneDown: return 17
        case .swapPaneLeft: return 18
        case .swapPaneRight: return 19
        case .swapPaneUp: return 20
        case .swapPaneDown: return 21
        case .movePaneToNewTab: return 22
        case .movePaneToPreviousTab: return 23
        case .movePaneToNextTab: return 24
        case .splitBestFit: return 25
        case .increaseFontSize: return 0
        case .decreaseFontSize: return 1
        case .resetFontSize: return 2
        case .scrollPageUp: return 3
        case .scrollPageDown: return 4
        case .scrollToTop: return 5
        case .scrollToBottom: return 6
        case .previousCommand: return 7
        case .nextCommand: return 8
        case .previousFailedCommand: return 9
        case .nextFailedCommand: return 10
        case .copyLastCommandOutput: return 11
        case .sendSelectionToAgent: return 12
        case .sendCommandOutputToAgent: return 13
        case .snapshotRunningCommandOutput: return 14
        case .exportCommandOutput: return 15
        case .openFileReferenceInCommand: return 16
        case .revealWorkingDirectory: return 17
        case .copyWorkingDirectoryPath: return 18
        case .changeDirectoryToParent: return 19
        case .changeDirectoryToProjectRoot: return 20
        case .openParentDirectoryInNewPane: return 21
        case .openProjectRootInNewPane: return 22
        case .searchCommandHistory: return 23
        case .copy: return 0
        case .paste: return 1
        case .selectAll: return 2
        case .find: return 3
        case .exportText: return 4
        case .composeText: return 5
        case .clearScreen: return 0
        case .clearHistory: return 1
        case .resetTerminal: return 2
        case .reconnectRemote: return 3
        case .killAndReconnectRemote: return 4
        case .browseRemoteFiles: return 5
        case .secureKeyboardEntry: return 6
        case .settings: return 0
        case .commandPalette: return 1
        }
    }
}
