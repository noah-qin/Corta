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

/// Putting a closed pane back, and writing what is in a pane to a file.
@MainActor
@Suite(.serialized)
struct ReopenClosedPaneTests {
    private func makeSplit(panes count: Int) -> SplitViewController {
        let split = SplitViewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        _ = split.view
        split.view.layoutSubtreeIfNeeded()
        for _ in 1..<count { split.splitFocusedPane(orientation: .columns) }
        split.view.layoutSubtreeIfNeeded()
        return split
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func aClosedPaneComesBackInItsOwnPlace() throws {
        let split = makeSplit(panes: 2)
        defer { split.teardown() }
        let closed = try #require(split.focusedPane)
        #expect(!split.canReopenClosedPane)

        split.closePane(closed)
        #expect(split.panes.count == 1)
        #expect(split.canReopenClosedPane)

        split.reopenClosedPane(nil)
        #expect(split.panes.count == 2)
        // A fresh child, not the old one — the pane is back, the process is
        // not, and the command is named "Reopen", not "Undo Close".
        #expect(split.panes.allSatisfy { $0.session != nil })
        #expect(!split.panes.contains { $0 === closed })
        // One reopen empties the record: there is nothing else to bring back.
        #expect(!split.canReopenClosedPane)
    }

    /// The record describes a position relative to a sibling. If the sibling
    /// closed too, that position no longer exists, and opening a pane
    /// somewhere arbitrary would not be a restore.
    @Test func aVanishedSiblingMeansNothingToReopen() throws {
        let split = makeSplit(panes: 2)
        defer { split.teardown() }
        let first = try #require(split.panes.first)
        let second = try #require(split.panes.last)
        split.closePane(second)
        #expect(split.canReopenClosedPane)
        // Closing the sibling as well leaves the record unusable.
        split.closePane(first)
        #expect(!split.canReopenClosedPane)
    }

    /// The last pane in a window is the window; closing it is the window's
    /// business (`SessionRestore`), not this record's.
    @Test func closingTheLastPaneRecordsNothing() throws {
        let split = makeSplit(panes: 1)
        defer { split.teardown() }
        let only = try #require(split.focusedPane)
        split.closePane(only)
        #expect(!split.canReopenClosedPane)
    }

    @Test func theMenuItemIsDisabledWithNothingToReopen() throws {
        let split = makeSplit(panes: 2)
        defer { split.teardown() }
        let item = NSMenuItem(
            title: "", action: #selector(SplitViewController.reopenClosedPane(_:)),
            keyEquivalent: "")
        #expect(!split.validateMenuItem(item))
        split.closePane(try #require(split.focusedPane))
        #expect(split.validateMenuItem(item))
    }

    @Test func closingAPrivatePaneRecordsNothingToReopen() throws {
        let split = SplitViewController(setup: .init(isPrivate: true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        defer {
            split.teardown()
            window.close()
        }
        _ = split.view
        split.view.layoutSubtreeIfNeeded()
        split.splitFocusedPane(orientation: .columns)
        split.view.layoutSubtreeIfNeeded()
        try #require(split.panes.count == 2)
        #expect(split.panes.allSatisfy { $0.isPrivate })

        let closed = try #require(split.focusedPane)
        split.closePane(closed)
        #expect(split.panes.count == 1)
        #expect(split.panes.allSatisfy { $0.isPrivate })
        #expect(!split.canReopenClosedPane)
        #expect(split.lastClosedPane == nil)
        let item = NSMenuItem(
            title: "", action: #selector(SplitViewController.reopenClosedPane(_:)),
            keyEquivalent: "")
        #expect(!split.validateMenuItem(item))
    }

    @Test func reopenRecordIsIsolatedPerTabAndRestoresOfflineCardIntent() throws {
        let frame = WindowState.Frame(NSRect(x: 0, y: 0, width: 960, height: 600))
        let cardID = UUID()
        let pending = WorkspacePaneStart.manualRemote(fallbackDirectory: nil)
        let firstTabState = WindowState(
            frame: frame,
            layout: .split(
                vertical: true, position: 0.4,
                first: .pane(directory: nil, isFocused: true, workspace: WorkspaceSlot(id: cardID, pending: pending)),
                second: .pane(
                    directory: nil, isFocused: false,
                    workspace: WorkspaceSlot(id: UUID(), pending: .manualPreset(fallbackDirectory: nil)))))
        let secondTabState = WindowState(
            frame: frame,
            layout: .pane(
                directory: nil, isFocused: true,
                workspace: WorkspaceSlot(id: UUID(), pending: .manualPreset(fallbackDirectory: nil))))
        let controller = TerminalWindowController(setup: .init(
            restore: firstTabState, directoriesChecked: true, deferRestoredShellSpawn: true))
        defer {
            for tab in controller.tabs { tab.split.teardown() }
            controller.window?.close()
        }
        controller.restoreTabs([secondTabState][...], selectedIndex: 0)
        try #require(controller.tabs.count == 2)
        let firstSplit = controller.tabs[0].split
        let secondSplit = controller.tabs[1].split
        let card = try #require(firstSplit.panesInLayoutOrder.first)
        try #require(card.workspacePaneID == cardID && card.pendingWorkspaceStart == pending)

        firstSplit.closePane(card)
        #expect(firstSplit.canReopenClosedPane && !secondSplit.canReopenClosedPane)
        #expect(firstSplit.lastClosedPane?.workspacePaneID == cardID)
        #expect(firstSplit.lastClosedPane?.pending == pending)
        #expect(secondSplit.lastClosedPane == nil)

        firstSplit.reopenClosedPane(nil)
        let restored = try #require(firstSplit.panesInLayoutOrder.first)
        #expect(restored !== card && restored.workspacePaneID == cardID)
        #expect(restored.pendingWorkspaceStart == pending && restored.session == nil)
        #expect(!firstSplit.canReopenClosedPane && secondSplit.panes.count == 1)
    }
}

/// The export's rule: the selection if there is one, the whole document if
/// there is not — and the same joining the clipboard does.
struct ExportTextTests {
    private static func terminal() -> Terminal {
        var terminal = Terminal(rows: 4, columns: 12, scrollbackLimit: 100)
        for line in 0..<8 { terminal.feed(Array("line\(line)\r\n".utf8)) }
        return terminal
    }

    @Test("with no selection the whole document is exported")
    func wholeDocument() {
        let grid = Self.terminal().grid
        let text = PaneCommands.exportableText(grid: grid, selection: nil)
        // Both ends: the scrollback's oldest line and the live screen's.
        #expect(text.contains("line0"))
        #expect(text.contains("line7"))
    }

    @Test("with a selection only the selection is exported")
    func selectionOnly() {
        let grid = Self.terminal().grid
        let selection = SelectionRange(
            anchor: SelectionPoint(row: -2, column: 0),
            head: SelectionPoint(row: -2, column: grid.columns - 1))
        let text = PaneCommands.exportableText(grid: grid, selection: selection)
        #expect(text.contains("line"))
        #expect(!text.contains("line0"))
        #expect(text.split(separator: "\n").count == 1)
    }

    /// A soft-wrapped line is one line in the file, exactly as it is one line
    /// on the clipboard — the `wrapped` flag is what both read.
    @Test("a soft-wrapped line exports as one line")
    func wrappedLinesJoin() {
        var terminal = Terminal(rows: 4, columns: 10, scrollbackLimit: 100)
        terminal.feed(Array("abcdefghijklmno".utf8))  // wraps at 10 columns
        let text = PaneCommands.exportableText(grid: terminal.grid, selection: nil)
        #expect(text.contains("abcdefghijklmno"))
    }

    /// A folder of exports has to stay readable, so the name says what it is
    /// and when it was taken.
    @Test("the suggested filename says what and when")
    func filename() {
        let date = Date(timeIntervalSince1970: 1_757_000_000)
        let history = PaneCommands.exportFilename(hasSelection: false, date: date)
        let selection = PaneCommands.exportFilename(hasSelection: true, date: date)
        #expect(history.hasPrefix("Corta History "))
        #expect(selection.hasPrefix("Corta Selection "))
        #expect(history.hasSuffix(".txt"))
        #expect(history != selection)
    }

    @Test func emptyAndSnapshotSelectionIsolation() {
        let empty = Terminal(rows: 4, columns: 10, scrollbackLimit: 10)
        #expect(PaneCommands.exportableText(grid: empty.grid, selection: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        var terminal = Terminal(rows: 4, columns: 12, scrollbackLimit: 10)
        terminal.feed(Array("alpha-line\r\nbeta-line".utf8))
        let snapshot = terminal.grid
        let selection = SelectionRange(
            anchor: SelectionPoint(row: 0, column: 0),
            head: SelectionPoint(row: 0, column: 4))
        terminal.feed(Array("\u{1B}[1;1HZZZZZ".utf8))
        #expect(PaneCommands.exportableText(grid: snapshot, selection: selection) == "alpha")
        #expect(PaneCommands.exportableText(grid: terminal.grid, selection: selection) == "ZZZZZ")
    }
}

/// The bytes that land on disk. The save panel is AppKit's and is not
/// in doubt; the encoding and the trailing newline are ours.
@MainActor
struct ExportWriteTests {
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("corta-export-\(UUID().uuidString)", isDirectory: true)
    private var journal: URL { root.appendingPathComponent("journal") }
    private var url: URL { root.appendingPathComponent("History.txt") }

    @Test("the file is UTF-8 and reads back byte for byte")
    func writesUTF8() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try PaneCommands.write("héllo 中文 🙂\nsecond line\n", to: url, journal: journal)
        let read = try String(contentsOf: url, encoding: .utf8)
        #expect(read == "héllo 中文 🙂\nsecond line\n")
    }

    /// grep, less and diff all treat a file with no final newline as
    /// malformed, and terminal output routinely ends mid-line.
    @Test("a missing final newline is added, and an existing one is not doubled")
    func trailingNewline() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try PaneCommands.write("no newline", to: url, journal: journal)
        #expect(try String(contentsOf: url, encoding: .utf8) == "no newline\n")
        try PaneCommands.write("has newline\n", to: url, journal: journal)
        #expect(try String(contentsOf: url, encoding: .utf8) == "has newline\n")
    }

    @Test("an export is readable by its owner only")
    func ownerOnly() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try PaneCommands.write("TOKEN=fake\n", to: url, journal: journal)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("an export into a folder with an inherited read ACL stays private")
    func exportDropsInheritedACL() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try OpenFileCommandTests.grantInheritedRead(on: root)
        try PaneCommands.write("TOKEN=fake\n", to: url, journal: journal)
        #expect(OpenFileCommandTests.hasExtendedACL(url) == false)
    }

    /// Atomic: a failed write leaves the previous file intact rather than a
    /// truncated one, which matters when the export is over a file the user
    /// already keeps.
    @Test("writing over an existing file replaces it whole")
    func atomicReplacement() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try PaneCommands.write("first\n", to: url, journal: journal)
        try PaneCommands.write("second\n", to: url, journal: journal)
        #expect(try String(contentsOf: url, encoding: .utf8) == "second\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: journal.path).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["History.txt", "journal"])
    }

    @Test("a write to an unwritable location throws rather than failing silently")
    func unwritableLocationThrows() {
        #expect(throws: (any Error).self) {
            try PaneCommands.write("x\n", to: URL(fileURLWithPath: "/no/such/dir/x.txt"), journal: journal)
        }
    }
}
