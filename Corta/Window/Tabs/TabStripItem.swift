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
import CortaTerminal

/// What the strip needs to draw one tab; built by the window controller.
struct TabStripItem: Equatable {
    /// The tab's identity (`TerminalTab.id`): what a rename or a menu
    /// command holds on to while the tabs around it close or move.
    var id: String
    var programs: [ProgramIcon]
    var name: String
    var context: String
    var toolTip: String
    var status: ProgramStatus?
    var progress: ProgramProgress?
    /// Separate from the editable name so a rename never saves a stale badge.
    var environmentPrefix = ""
    var displayedName: String { environmentPrefix + name }
    /// The tab's position, from 1, shown before its title while another tab
    /// shows the same title (#528); nil for a title no other tab shares.
    var number: Int?

    /// Whether `other` is this item with another tooltip: nothing a tab draws
    /// or lays out changed.
    func differsOnlyInToolTip(from other: TabStripItem) -> Bool {
        var same = other
        same.toolTip = toolTip
        return same == self && other.toolTip != toolTip
    }

    /// The title as the tab shows it: the name, then the context.
    var title: String { context.isEmpty ? displayedName : displayedName + " " + context }

    /// `items` in strip order, each whose title another also shows numbered
    /// by its position, the rest not (#528). Numbers are positions, not
    /// counts within a group: the number a tab shows is the one ⌘1–⌘8 select
    /// it by, and they follow the tabs as they move, open and close.
    static func numberingDuplicates(_ items: [TabStripItem]) -> [TabStripItem] {
        var counts: [String: Int] = [:]
        for item in items { counts[item.title, default: 0] += 1 }
        return items.enumerated().map { index, item in
            var numbered = item
            numbered.number = counts[item.title, default: 0] > 1 ? index + 1 : nil
            return numbered
        }
    }
}

/// What the strip asks of its window (`TerminalWindowController`).
@MainActor
protocol TabStripDelegate: AnyObject {
    func tabStrip(_: TabStripView, select index: Int)
    func tabStrip(_: TabStripView, close index: Int)
    func tabStrip(_: TabStripView, closeOthersThan index: Int)
    func tabStrip(_: TabStripView, move from: Int, to: Int)
    /// By identity: an edit can end while the strip is a refresh behind.
    func tabStrip(_: TabStripView, rename tab: String, to title: String?)
    func tabStripNewTab(_: TabStripView)
    /// A tab dragged off the strip and let go at `point`, in screen
    /// coordinates: into another window's strip, or a window of its own.
    func tabStrip(_: TabStripView, drop index: Int, atScreenPoint point: NSPoint)
    /// The tab's context menu: Move Tab to New Window.
    func tabStrip(_: TabStripView, moveToNewWindow index: Int)
}
