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
import Testing
@testable import Corta

@MainActor
struct CommandPaletteAnnouncementTests {
    @Test func spokenShortcutsPreserveModifiersAndSpecialKeys() {
        #expect(Shortcut.spokenName(forDisplayText: "⌘N") == "Command N")
        #expect(Shortcut.spokenName(forDisplayText: "⌃⌥⇧⌘←") ==
            "Control Option Shift Command " + L10n.text("commandPalette.key.left"))
        #expect(Shortcut.spokenName(forDisplayText: "⇧⌘]") ==
            "Shift Command " + L10n.text("commandPalette.key.closeBracket"))
        #expect(Shortcut.spokenName(forDisplayText: "") == "")
    }

    @Test func arrowKeysAnnounceOnlyTheNewSelectableResult() {
        let model = CommandPaletteModel(agents: { [] }, paneMoveTargets: { [] })
        model.pickAgentPane([.init(id: UUID(), title: "Studio"), .init(id: UUID(), title: "Archive")])
        let view = CommandPaletteView(model: model)
        var names = [String]()
        view.moveSelection(by: -1) { names.append($0) }
        #expect(names.isEmpty)
        view.moveSelection(by: 1) { names.append($0) }
        view.moveSelection(by: 1) { names.append($0) }
        #expect(names == ["Archive"])
        view.moveSelection(by: -1) { names.append($0) }
        #expect(names == ["Archive", "Studio"])
        model.query = "no matches"
        view.moveSelection(by: 1) { names.append($0) }
        #expect(names.count == 2)
    }

    @Test func announcementSkipsDisabledCommandsAndKeepsTheShortcut() throws {
        let model = CommandPaletteModel(agents: { [] }, paneMoveTargets: { [] })
        model.isCommandAvailable = { $0 != .newWindow }
        model.reset()
        let view = CommandPaletteView(model: model)
        var names = [String]()
        view.moveSelection(by: 1) { names.append($0) }
        let selected = try #require(model.rows.first { $0.id == model.selectedRowID })
        guard case .command(let command, _, let shortcut, true) = selected else {
            Issue.record("Expected an enabled command")
            return
        }
        #expect(command != .newWindow)
        let spoken = Shortcut.spokenName(forDisplayText: shortcut)
        #expect(names == [shortcut.isEmpty ? command.title : "\(command.title), \(spoken)"])
    }
}
