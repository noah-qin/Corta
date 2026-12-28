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
import SwiftUI
import Testing
@testable import Corta

@MainActor
struct CommandSearchFieldTests {
    private func searchField(in root: NSView) -> NSSearchField? {
        if let field = root as? NSSearchField { return field }
        for child in root.subviews {
            if let field = searchField(in: child) { return field }
        }
        return nil
    }

    @Test(arguments: ["", "中文", "öffnen", "tab"])
    func paletteReservesSpaceOutsideTheEditor(query: String) throws {
        let model = CommandPaletteModel()
        model.query = query
        let host = NSHostingView(rootView: CommandPaletteView(model: model))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: CommandPaletteView.size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let field = try #require(searchField(in: host))
        let cell = try #require(field.cell as? NSSearchFieldCell)
        // Beyond the panel and row padding, leave room for the symbol.
        #expect(field.convert(field.bounds, to: host).minX > 14 + 6 + 10)
        #expect(cell.searchButtonCell == nil)
        #expect(cell.cancelButtonCell != nil)
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        let name = L10n.text("commandPalette.placeholder")
        for _ in 0..<2 {
            window.makeFirstResponder(nil)
            CommandPaletteController.focusSearch(in: window, root: host)
            let editor = try #require(field.currentEditor())
            #expect(window.firstResponder === editor)
            #expect(editor.string == query)
            #expect(field.accessibilityLabel() == name)
            #expect(cell.accessibilityLabel() == name)
        }
        let coordinator = try #require(field.delegate as? CommandSearchField.Coordinator)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let escape = #selector(NSResponder.cancelOperation(_:))
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        #expect(!coordinator.control(field, textView: editor, doCommandBy: escape))
        #expect(dismissals == 0)
        editor.unmarkText()
        #expect(coordinator.control(field, textView: editor, doCommandBy: escape))
        #expect(dismissals == 1)
    }

    @Test func historyKeepsNativeSearchAndClearButtons() throws {
        let search = CommandSearchField(
            text: .constant("ls"), prompt: L10n.text("commandHistory.searchPlaceholder"), size: 15)
        let host = NSHostingView(rootView: search)
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 44)
        host.layoutSubtreeIfNeeded()
        let field = try #require(searchField(in: host))
        let cell = try #require(field.cell as? NSSearchFieldCell)
        #expect(cell.searchButtonCell != nil)
        #expect(cell.cancelButtonCell != nil)
        #expect(field.stringValue == "ls")
    }
}
