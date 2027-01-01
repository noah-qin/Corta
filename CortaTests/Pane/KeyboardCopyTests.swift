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
import Testing

@testable import Corta

@MainActor
struct KeyboardCopyTests {
    @Test func keyboardTravelSkipsWideSpacersAndSelectsTokens() {
        var terminal = Terminal(rows: 4, columns: 60)
        terminal.feed(Array("界 76a2f7d src/App.swift:27:9 https://example.org/foo\r".utf8))
        let grid = terminal.grid
        var cursor = KeyboardCopyCursor(grid: grid, scrollOffset: 0)
        #expect(Selection.text(of: cursor.selection(in: grid), in: grid) == "界")
        cursor.move(.right, in: grid)
        #expect(cursor.head.column == 2)
        cursor.move(.left, in: grid)
        #expect(cursor.head.column == 0)
        for token in ["76a2f7d", "src/App.swift:27:9", "https://example.org/foo"] {
            cursor.move(.nextWord, in: grid)
            cursor.pickToken(in: grid)
            #expect(Selection.text(of: cursor.selection(in: grid), in: grid) == token)
        }
        cursor.move(.previousWord, in: grid)
        cursor.toggle(.line)
        #expect(Selection.text(of: cursor.selection(in: grid), in: grid).hasPrefix("界 76a2f7d"))
    }

    @Test func rectangleMatchesRendererAndAccessibility() {
        var terminal = Terminal(rows: 3, columns: 20)
        terminal.feed(Array("ab-secret\r\ncd-private\r\nef-other\u{1B}[H".utf8))
        let grid = terminal.grid
        var cursor = KeyboardCopyCursor(grid: grid, scrollOffset: 0)
        cursor.toggle(.rectangle)
        cursor.move(.right, in: grid)
        cursor.move(.down, in: grid)
        cursor.move(.down, in: grid)
        let range = cursor.selection(in: grid)
        let app = TerminalSelection(range, grid: grid)
        var columns = [Range<Int>]()
        TerminalRenderer.selectedColumns(app, grid: grid, offset: 0, into: &columns)
        #expect(columns == [0..<2, 0..<2, 0..<2])
        #expect(Selection.text(of: range, in: grid) == "ab\ncd\nef")
        let snapshot = TerminalAccessibilitySnapshot(grid: grid, selection: range)
        let text = snapshot.selectedRanges.map { (snapshot.text as NSString).substring(with: $0) }
        #expect(text == ["ab", "cd", "ef"])
        let linear = TerminalSelection(SelectionRange(start: range.start, end: range.end), grid: grid)
        #expect(!TerminalRenderer.selectionsEqual(app, linear))
    }

    @Test func rectangularAgentPayloadNeverIncludesAdjacentColumns() throws {
        var terminal = Terminal(rows: 3, columns: 8)
        terminal.feed(Array("absecretcdhidden".utf8))
        let range = SelectionRange(rectangleFrom: .init(row: 0, column: 0), to: .init(row: 1, column: 1))
        let payload = try #require(AgentPanePayload.make(
            range: range, in: terminal.grid, paneName: "Grid", host: nil, directory: nil,
            command: nil, exitStatus: nil))
        #expect(payload.fencedBody.contains("ab\ncd"))
        #expect(!payload.text.contains("secret") && !payload.text.contains("hidden"))
    }

    @Test func commandJumpSelectsOnlyCompletedOutput() {
        var terminal = Terminal(rows: 8, columns: 30)
        for name in ["first", "second"] {
            let command = "\u{1B}]133;A\u{7}$ test\r\n\u{1B}]133;C\u{7}\(name)\r\n\u{1B}]133;D;1\u{7}"
            terminal.feed(Array(command.utf8))
        }
        let grid = terminal.grid
        var cursor = KeyboardCopyCursor(grid: grid, scrollOffset: 0)
        for (operation, expected) in [(KeyboardCopyCursor.Command.previous, "second"), (.previous, "first"),
                                       (.next, "second")] {
            cursor.pickCommand(operation, in: grid, records: terminal.commandRecords.recordsInOrder)
            #expect(Selection.text(of: cursor.selection(in: grid), in: grid) == expected)
        }
    }

    @Test func commandJumpNeverSelectsAnUnmarkedContinuationOrReplacedPrompt() throws {
        var terminal = Terminal(rows: 8, columns: 48)
        let command = "\u{1B}]133;A\u{7}$ test\r\nprivate command continuation\r\n\u{1B}]133;D;1\u{7}"
        terminal.feed(Array(command.utf8))
        let records = terminal.commandRecords.recordsInOrder
        let record = try #require(records.first)
        #expect(record.didFail && record.outputStartRow == nil)
        var grid = terminal.grid
        var cursor = KeyboardCopyCursor(grid: grid, scrollOffset: 0)
        let before = cursor.selection(in: grid)
        for direction in [KeyboardCopyCursor.Command.previous, .current] {
            cursor.pickCommand(direction, in: grid, records: records)
            #expect(cursor.selection(in: grid) == before)
        }
        var marked = record
        marked.outputStartRow = record.promptRow + 1
        grid.setMark(.none, atAbsoluteRow: record.promptRow)
        cursor.pickCommand(.current, in: grid, records: [marked])
        #expect(cursor.selection(in: grid) == before)
    }

    @Test func scrollAnchorsFollowOutputAndExpire() {
        var terminal = Terminal(rows: 3, columns: 15, scrollbackLimit: 4)
        terminal.feed(Array("0\r\n1\r\n2\r\n3\r\n4".utf8))
        var cursor = KeyboardCopyCursor(grid: terminal.grid, scrollOffset: 1)
        cursor.move(.first, in: terminal.grid)
        cursor.toggle(.character)
        cursor.move(.down, in: terminal.grid)
        #expect(cursor.visibleOffset(from: 0, in: terminal.grid) == 1)
        terminal.feed(Array("\r\n5".utf8))
        let valid = cursor.reanchor(in: terminal.grid)
        #expect(valid)
        #expect(cursor.restoredOffset(in: terminal.grid) == 2)
        #expect(Selection.text(of: cursor.selection(in: terminal.grid), in: terminal.grid) == "0\n1")
        terminal.feed(Array("\r\n6\r\n7\r\n8".utf8))
        let expired = cursor.reanchor(in: terminal.grid)
        #expect(!expired)
    }

    @Test func keyboardModesKeepControlVSeparateFromPaste() throws {
        for (flags, expected) in [(NSEvent.ModifierFlags.control, "rectangle"), (.command, ""), ([], "v")] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
            #expect(PaneKeyboardCopy.key(event) == expected)
        }
    }

    @Test func reverseRectangleAcrossSoftWrapEmptyShortAndWideLinesStaysStable() {
        var terminal = Terminal(rows: 6, columns: 10)
        terminal.feed(Array("0123456789abcd\r\n\r\nxy\r\nab界cd中".utf8))
        let grid = terminal.grid
        var cursor = KeyboardCopyCursor(grid: grid, scrollOffset: 0)
        for _ in 0..<3 { cursor.move(.left, in: grid) }
        #expect(cursor.head == SelectionPoint(row: 4, column: 4))
        cursor.toggle(.rectangle)
        cursor.move(.left, in: grid)
        for _ in 0..<4 { cursor.move(.up, in: grid) }
        let range = cursor.selection(in: grid)
        let lines = Selection.text(of: range, in: grid).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.map(String.init) == ["234", "cd", "", "", "界c"])
        var columns = [Range<Int>]()
        TerminalRenderer.selectedColumns(TerminalSelection(range, grid: grid), grid: grid, offset: 0, into: &columns)
        #expect(columns.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= grid.columns })
    }
}
