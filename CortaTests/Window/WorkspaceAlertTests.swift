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
import Testing

@testable import Corta

@MainActor
@Suite(.serialized)
struct WorkspaceAlertTests {
    private func problem(_ index: Int, _ title: String) -> WorkspaceGeometry.Problem {
        .init(tabIndex: index, title: title, minimum: CGSize(width: 2_000, height: 660))
    }

    @Test func duplicateNamesIncludeTabNumberAndSize() {
        let alert = WorkspaceAlert.oversized([problem(2, "Dev"), problem(7, "Dev")])
        #expect(alert.accessoryView == nil)
        for number in [3, 8] {
            let label = L10n.format("workspace.tab", number) + " · Dev   2000 × 660"
            #expect(alert.informativeText.contains(label))
        }
        #expect(alert.buttons.map(\.title) == [L10n.text("workspace.retry"), L10n.text("common.cancel")])
    }

    @Test func allOffscreenTabsRemainReadableInABoundedList() throws {
        let problems = (0..<12).map { index in problem(index, String(repeating: "long-name", count: 65)) }
        let alert = WorkspaceAlert.oversized(problems)
        alert.layout()
        let scroll = try #require(alert.accessoryView as? NSScrollView)
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(scroll.borderType == .noBorder && scroll.layer?.cornerRadius == CortaDesign.Radius.control)
        #expect(scroll.layer?.masksToBounds == true && !text.drawsBackground)
        #expect(text.string.hasPrefix(L10n.format("workspace.tab", 1) + "   2000 × 660"))
        #expect(scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(scroll.frame.height <= 150 && scroll.frame.width <= 320)
        #expect(!text.isEditable && text.isSelectable && text.textContainer?.widthTracksTextView == true)
        #expect(text.string.split(separator: "\n").count == problems.count)
        #expect(text.string.contains(problems[0].title))
        #expect(text.string.contains(L10n.format("workspace.tab", 12)))
        #expect(alert.window.frame.height < 620)
        #expect(alert.window.frame.width < 640)
        #expect(alert.buttons.count == 2)
    }

    @Test func clearKeepsCancelAsInitialFocusAfterLayout() throws {
        let alert = WorkspaceManagement.clearConfirmation(names: ["Studio"])
        alert.layout()
        #expect(alert.messageText == L10n.text("workspace.clearSingleTitle"))
        let list = try #require(alert.accessoryView as? NSScrollView)
        #expect((list.documentView as? NSTextView)?.string == "Studio")
        let cancel = try #require(alert.buttons.first)
        let clear = try #require(alert.buttons.last)
        #expect(alert.window.initialFirstResponder === cancel)
        #expect(cancel.keyEquivalent == "\u{1B}")
        #expect(!cancel.hasDestructiveAction)
        #expect(alert.window.defaultButtonCell == nil)
        #expect(clear.keyEquivalent.isEmpty)
        #expect(clear.hasDestructiveAction)
    }

    @Test func clearShowsTheCountAndAllLayoutNamesInDisplayOrder() throws {
        let alert = WorkspaceManagement.clearConfirmation(names: ["Studio 10", "Studio 2"])
        alert.layout()
        #expect(alert.messageText == L10n.format("workspace.clearTitle", 2))
        let list = try #require(alert.accessoryView as? NSScrollView)
        #expect((list.documentView as? NSTextView)?.string == "Studio 2\nStudio 10")
        #expect(alert.window.defaultButtonCell == nil)
        #expect(alert.window.initialFirstResponder === alert.buttons.first)
    }

    @Test func clearKeepsLongAndRepeatedNamesInTheBoundedList() throws {
        let name = String(repeating: "工作区", count: 50)
        let names = [name, name, name + "2"]
        let alert = WorkspaceManagement.clearConfirmation(names: names)
        alert.layout()
        let list = try #require(alert.accessoryView as? NSScrollView)
        let text = try #require(list.documentView as? NSTextView)
        #expect(alert.messageText == L10n.format("workspace.clearTitle", names.count))
        #expect(alert.informativeText == L10n.text("workspace.clearBody"))
        #expect(text.string == names.joined(separator: "\n"))
        #expect(list.frame.height <= 144 && list.hasVerticalScroller && !list.hasHorizontalScroller)
        #expect(text.textContainer?.widthTracksTextView == true && text.isSelectable && !text.isEditable)
        #expect(alert.window.defaultButtonCell == nil && alert.window.initialFirstResponder === alert.buttons.first)
    }

    @Test func removeShowsTheCompleteNameAndRequiresAnExplicitChoice() throws {
        let name = String(repeating: "工作区", count: 55)
        let short = WorkspaceAlert.inlineName(name)
        #expect(short.contains("…") && short.count <= 44)
        let alert = WorkspaceManagement.confirmation(
            title: L10n.format("workspace.removeTitle", short), detail: L10n.text("workspace.removeBody"), clear: false)
        WorkspaceAlert.showFullNameIfNeeded(name, in: alert)
        let scroll = try #require(alert.accessoryView as? NSScrollView)
        #expect((scroll.documentView as? NSTextView)?.string == name)
        #expect(alert.window.defaultButtonCell == nil)
        #expect(alert.buttons.first(where: { $0.keyEquivalent == "\u{1B}" })?.title == L10n.text("common.cancel"))
        #expect(!alert.buttons.contains { $0.keyEquivalent == "\r" })
        #expect(WorkspaceAlert.inlineName("Dev") == "Dev")
    }
}
