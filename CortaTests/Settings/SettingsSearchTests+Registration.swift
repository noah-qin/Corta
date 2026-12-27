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

import Testing

@testable import Corta

extension SettingsSearchTests {
    @Test func labelsAndKeysResolveToRows() {
        for query in ["paste-warning", " PASTE   warning ", "粘贴前警告", "Paste warning"] {
            #expect(SettingsSearch.results(query).first == .control(.pasteWarning))
        }
        for query in ["restore-ssh-destinations", "Restore SSH destinations", "恢复 SSH 目的地", "恢复SSH目的地"] {
            #expect(SettingsSearch.results(query).first == .control(.restoreSSHDestinations))
        }
        for query in ["bind.split-right", "Split Pane Right", "向右拆分窗格"] {
            #expect(SettingsSearch.results(query).first == .command(.splitRight))
            #expect(SettingsSearch.commands(matching: query) == [.splitRight])
        }
        #expect(SettingsSearch.results(" \n ") == SettingsView.Category.allCases.map(SettingsDestination.page))
        #expect(SettingsSearch.results("no-such-setting-9834421").isEmpty)
        #expect(SettingsSearch.results("bind.quick-terminal").isEmpty)
        #expect(SettingsSearch.results("server-environments").first == .control(.serverEnvironments))
        #expect(SettingsSearch.commands(matching: "bind.server-environments") == [.manageEnvironments])
        #expect(SettingsSearch.results("quick-terminal-screen").isEmpty)
        #expect(SettingsSearch.results("Keyboard & Mouse").first == .page(.keyboardMouse))
        #expect(SettingsSearch.results("键盘与鼠标").first == .page(.keyboardMouse))
        #expect(SettingsSearch.results("update-auto-check", updates: false).isEmpty)
        #expect(SettingsSearch.results("suggest-applications-folder", updates: false).isEmpty)
        #expect(SettingsSearch.results(L10n.text("status.item.cpu")).contains(.metric(.cpu)))
        for query in ["paste", "font", "SSH", "tab", "粘贴"] {
            let results = SettingsSearch.results(query)
            #expect(!results.isEmpty)
            #expect(results.count == Set(results).count)
        }
    }

    @Test func registrationCoversScalarKeysAndCommands() {
        let keys = Configuration.scalarSections.flatMap { $0.keys.map(\.name) }
        #expect(Setting.allCases.flatMap(\.keys).sorted() == keys.sorted())
        for setting in Setting.allCases {
            for key in setting.keys {
                #expect(SettingsSearch.results(key, updates: true).first == .control(setting))
            }
        }
        for command in TerminalCommand.allCases {
            #expect(SettingsSearch.results("bind." + command.rawValue).first == .command(command))
            #expect(SettingsSearch.results("sequence." + command.rawValue).first == .command(command))
        }
    }
}
