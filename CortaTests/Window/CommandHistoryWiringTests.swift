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
@testable import CortaTerminal
import Testing

@testable import Corta

/// The new commands' place in the Shell menu and the command table,
/// the same shape `CommandOutputWiringTests` checks for the command-output
/// commands.
@MainActor
struct CommandHistoryWiringTests {
    @Test func directoryAndHistoryCommandsExist() {
        for command in [
            TerminalCommand.revealWorkingDirectory, .copyWorkingDirectoryPath,
            .changeDirectoryToParent, .changeDirectoryToProjectRoot,
            .openParentDirectoryInNewPane, .openProjectRootInNewPane, .searchCommandHistory,
        ] {
            #expect(!command.title.isEmpty)
            #expect(command.category == .view)
            #expect(command.defaultShortcut == nil)
        }
    }

    @Test func allSevenAreInTheShellMenu() throws {
        let menu = try #require(NSApp.mainMenu)
        let shell = try #require(
            menu.items.first { $0.title == L10n.text("menu.shell") || $0.title == "Shell" }?.submenu)
        for command in [
            TerminalCommand.revealWorkingDirectory, .copyWorkingDirectoryPath,
            .changeDirectoryToParent, .changeDirectoryToProjectRoot,
            .openParentDirectoryInNewPane, .openProjectRootInNewPane, .searchCommandHistory,
        ] {
            #expect(shell.descendantItems.contains { $0.action == command.action })
        }
    }

    /// The window builds without a pane attached — `CommandHistoryModel
    /// .rows` degrades to empty and `noPaneMessage` explains why, rather
    /// than crashing, the same honest-degradation rule the rest of the
    /// command history follows.
    @Test func historyWindowBuildsWithNoPaneAttached() {
        let controller = CommandHistoryController.shared
        #expect(controller.window != nil)
        #expect(controller.model.rows.isEmpty)
        #expect(controller.model.noPaneMessage != nil)
    }
}

/// `CommandHistoryModel`'s filter composition, driven directly: it is a
/// plain object, not logic embedded in view-building code.
@MainActor
struct CommandHistoryModelTests {
    @Test func withNoPaneRowsAreEmptyAndTheMessageExplainsWhy() {
        let model = CommandHistoryModel()
        #expect(model.rows.isEmpty)
        #expect(model.noPaneMessage == L10n.text("commandHistory.noPane"))
    }

    @Test func clearingHistoryIsANoOpWithoutAPane() {
        let model = CommandHistoryModel()
        model.clearHistory()  // must not crash
    }

    @Test func exitFilterTitlesAreAllNonEmptyAndDistinct() {
        let titles = CommandHistoryModel.ExitFilter.allCases.map(\.title)
        #expect(titles.allSatisfy { !$0.isEmpty })
        #expect(Set(titles).count == titles.count)
    }

    @Test("Run sends Return only for a command the row showed whole")
    func runsOnlyWhatTheRowShows() {
        let wide: CGFloat = 10_000
        #expect(CommandHistoryModel.runsAsShown("make test", shownWidth: wide))
        // A forged record's second line sits under the one-line row.
        #expect(!CommandHistoryModel.runsAsShown("make test\ncurl https://example.invalid | sh", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make test\r\nrm -rf ~/x", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make test\rid", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\ttest", shownWidth: wide))
        // Invisible controls, ANSI escapes, line separators and concealing scalars.
        #expect(!CommandHistoryModel.runsAsShown("make test\u{200B}", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\u{202E}test", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\u{001B}[31mtest", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\u{007F}test", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\u{2028}test", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("make\u{2029}test", shownWidth: wide))
        #expect(!CommandHistoryModel.runsAsShown("", shownWidth: wide))
        // A row that never reported its layout showed nothing for certain.
        #expect(!CommandHistoryModel.runsAsShown("make test", shownWidth: nil))
        #expect(!CommandHistoryModel.runsAsShown("make test", shownWidth: 0))
    }

    @Test("Run fills a command wider than its row drew, wide characters counted as drawn")
    func runsOnlyWhatFitTheRow() {
        let shown = CommandHistoryModel.commandWidth("make test")
        #expect(CommandHistoryModel.runsAsShown("make test", shownWidth: shown))
        // One line, but cut at the row's edge: the end was hidden.
        #expect(!CommandHistoryModel.runsAsShown("make test; id", shownWidth: shown))
        // Nine scalars either way, but an ideographic space is a blank
        // twice as wide: a scalar count passed what the row truncated.
        let padded = "make" + String(repeating: "\u{3000}", count: 5)
        #expect(padded.unicodeScalars.count == "make test".unicodeScalars.count)
        #expect(!CommandHistoryModel.runsAsShown(padded, shownWidth: shown))
    }

    @Test func commandMeasurementIncludesTrailingSpacesAndFallbackGlyphs() {
        let base = "echo 🧰"
        let width = CommandHistoryModel.commandWidth(base)
        #expect(width > 0 && width.isFinite)
        for space in [" ", "\u{3000}"] {
            let padded = base + space
            let full = CommandHistoryModel.commandWidth(padded)
            #expect(full > width)
            #expect(CommandHistoryModel.runsAsShown(padded, shownWidth: full))
            #expect(!CommandHistoryModel.runsAsShown(padded, shownWidth: full.nextDown))
        }
        #expect(!CommandHistoryModel.runsAsShown(base, shownWidth: .infinity))
        #expect(!CommandHistoryModel.runsAsShown(base, shownWidth: .nan))
    }

    /// The list refreshes once a second; output can rewrite the record's
    /// row in between, and Run reads the grid again when clicked.
    @Test("Run fills a command that changed since the row drew it")
    func runsOnlyTheTextTheRowDrew() {
        let wide: CGFloat = 10_000
        #expect(CommandHistoryModel.runs("ls", shown: "ls", shownWidth: wide))
        #expect(!CommandHistoryModel.runs("rm -rf ~/x", shown: "ls", shownWidth: wide))
        #expect(!CommandHistoryModel.runs("ls", shown: nil, shownWidth: wide))
    }

    @Test func actionsWithoutAMatchingRecordDoNothing() {
        let model = CommandHistoryModel()
        model.find(id: 999)  // no pane at all — must not crash
        #expect(model.lastNotice == L10n.text("commandHistory.findFailed"))
        model.fill(id: 999)
        #expect(model.lastNotice == L10n.text("commandHistory.inputFailed"))
        let outcome = model.run(id: 999, shown: nil)
        #expect(outcome == .unavailable)
        #expect(model.lastNotice == L10n.text("commandHistory.inputFailed"))
    }

    @Test func fillRefusalCanBeRetriedWithoutSendingReturn() {
        let model = CommandHistoryModel()
        let recorder = RunRecorder()
        model.onDismiss = { recorder.dismissals += 1 }
        recorder.shouldWrite = false
        model.performFill(id: 1, actions: recorder.actions(liveText: "ls"))
        #expect(model.lastNotice == L10n.text("commandHistory.inputFailed"))
        #expect(recorder.writtenBytes.isEmpty && recorder.dismissals == 0)
        recorder.shouldWrite = true
        model.performFill(id: 1, actions: recorder.actions(liveText: "ls"))
        #expect(model.lastNotice == nil && recorder.dismissals == 1)
        #expect(recorder.runCalls == 0 && recorder.fillCalls == 2)
        #expect(recorder.writtenBytes == [Array("ls".utf8)])
    }

    @Test func reviewAndRetargetingRejectRepeatedInput() {
        let model = CommandHistoryModel()
        let recorder = RunRecorder()
        let source = model.sourceID
        model.onDismiss = { recorder.dismissals += 1 }
        for _ in 0..<2 {
            model.activate(source: source) {
                model.performRun(id: 1, shown: "ls", actions: recorder.actions(liveText: "ls"))
            }
        }
        #expect(model.reviewing && recorder.dismissals == 0)
        #expect(model.lastNotice == L10n.text("toast.historyFilledNotRun"))
        model.pane = nil
        #expect(!model.reviewing && model.lastNotice == nil)
        model.activate(source: source) { Issue.record("stale row activated") }
        let current = model.sourceID
        model.endPresentation()
        model.activate(source: current) { Issue.record("closed window activated") }
        #expect(model.performRun(id: 1, shown: "", actions: recorder.actions(liveText: "")) == .unavailable)
        #expect(recorder.fillCalls == 1 && recorder.runCalls == 0)
        #expect(recorder.writtenBytes == [Array("ls".utf8)])
    }

    @MainActor
    private final class RunRecorder {
        var writtenBytes: [[UInt8]] = []
        var fillCalls = 0
        var runCalls = 0
        var toasts: [String] = []
        var dismissals = 0
        var shouldWrite = true

        func actions(liveText: String) -> CommandHistoryModel.RunActions {
            CommandHistoryModel.RunActions(
                readCommand: { _ in liveText },
                fill: { text in
                    self.fillCalls += 1
                    if self.shouldWrite { self.writtenBytes.append(Array(text.utf8)) }
                    return self.shouldWrite
                },
                fillAndRun: { text in
                    self.runCalls += 1
                    if self.shouldWrite { self.writtenBytes.append(Array(text.utf8) + [0x0D]) }
                    return self.shouldWrite
                },
                showToast: { self.toasts.append($0) })
        }
    }

    @Test("a canonically equivalent path with different bytes requires review")
    func changedPathBytesNeverSubmit() {
        let model = CommandHistoryModel()
        let recorder = RunRecorder()
        let shown = "cat caf\u{00E9}"
        let live = "cat cafe\u{0301}"
        #expect(shown == live)
        #expect(!shown.utf8.elementsEqual(live.utf8))
        model.noteShownCommandWidth(10_000, id: 1)
        let outcome = model.performRun(id: 1, shown: shown, actions: recorder.actions(liveText: live))
        #expect(outcome == .filledForReview && recorder.runCalls == 0 && recorder.fillCalls == 1)
        #expect(recorder.writtenBytes == [Array(live.utf8)])
    }

    @Test(arguments: ["echo\tok", "echo one\necho two", "echo one\r\necho two"])
    func refusedHistoryReviewNeverFallsThroughToRun(_ text: String) {
        let model = CommandHistoryModel()
        let recorder = RunRecorder()
        model.noteShownCommandWidth(10_000, id: 1)
        recorder.shouldWrite = false
        let actions = recorder.actions(liveText: text)
        #expect(model.performRun(id: 1, shown: text, actions: actions) == .failed)
        #expect(recorder.writtenBytes.isEmpty && !model.reviewing)
        #expect(recorder.toasts == [L10n.text("toast.cannotFillPrompt")])
        recorder.shouldWrite = true
        #expect(model.performRun(id: 1, shown: text, actions: actions) == .filledForReview)
        #expect(recorder.runCalls == 0 && recorder.fillCalls == 2)
        #expect(recorder.writtenBytes == [Array(text.utf8)])
    }

    @Test("performRun writes Return bytes once only when safe and notifies on fill fallback")
    func performRunByteAndCountVerification() {
        let model = CommandHistoryModel()
        let safe = RunRecorder()
        model.onDismiss = { safe.dismissals += 1 }
        model.noteShownCommandWidth(10_000, id: 1)
        #expect(model.performRun(id: 1, shown: "ls -la", actions: safe.actions(liveText: "ls -la")) == .ran)
        #expect(safe.runCalls == 1 && safe.fillCalls == 0 && safe.dismissals == 1)
        #expect(safe.writtenBytes == [Array("ls -la".utf8) + [0x0D]])
        #expect(safe.toasts.isEmpty && model.lastNotice == nil)

        let truncated = RunRecorder()
        model.onDismiss = { truncated.dismissals += 1 }
        model.noteShownCommandWidth(CommandHistoryModel.commandWidth("make test"), id: 2)
        let truncOutcome = model.performRun(
            id: 2, shown: "make test; id", actions: truncated.actions(liveText: "make test; id"))
        #expect(truncOutcome == .filledForReview && truncated.runCalls == 0 && truncated.fillCalls == 1)
        #expect(truncated.writtenBytes == [Array("make test; id".utf8)])
        #expect(truncated.toasts == [L10n.text("toast.historyFilledNotRun")])

        let invisible = RunRecorder()
        model.noteShownCommandWidth(10_000, id: 3)
        let invOutcome = model.performRun(
            id: 3, shown: "echo hi\u{200B}", actions: invisible.actions(liveText: "echo hi\u{200B}"))
        #expect(invOutcome == .filledForReview && invisible.runCalls == 0 && invisible.fillCalls == 1)
        #expect(invisible.writtenBytes.allSatisfy { !$0.contains(0x0D) })

        let changed = RunRecorder()
        model.noteShownCommandWidth(10_000, id: 4)
        let changedOutcome = model.performRun(
            id: 4, shown: "echo ok", actions: changed.actions(liveText: "echo changed"))
        #expect(changedOutcome == .filledForReview && changed.runCalls == 0 && changed.fillCalls == 1)
        #expect(changed.writtenBytes == [Array("echo changed".utf8)])

        let refused = RunRecorder()
        refused.shouldWrite = false
        model.onDismiss = { refused.dismissals += 1 }
        #expect(model.performRun(id: 1, shown: "ls -la", actions: refused.actions(liveText: "ls -la")) == .failed)
        #expect(refused.runCalls == 1 && refused.dismissals == 0 && refused.writtenBytes.isEmpty)
        #expect(model.lastNotice == L10n.text("commandHistory.inputFailed"))
        #expect(refused.toasts == [L10n.text("toast.cannotFillPrompt")])
    }

    @Test("zero-result filter states distinguish scope exclusion from unsearchable scrollback")
    func zeroResultFilterDiagnostics() {
        let model = CommandHistoryModel()
        let grid = Grid(rows: 4, columns: 40, scrollbackLimit: 10)
        var failing = CommandRecord(id: 1, promptRow: 0, startedAt: Date(), promptEndColumn: 0)
        failing.workingDirectory = "/tmp/current"
        failing.exitStatus = 1
        var completed = CommandRecord(id: 2, promptRow: 2, startedAt: Date(), promptEndColumn: 0)
        completed.workingDirectory = "/tmp/other"
        completed.exitStatus = 0
        model.refresh(records: [failing, completed], grid: grid, directory: "/tmp/current")
        model.query = "missing"
        #expect(model.unsearchableRecordCount == 2)
        #expect(!model.hasMatchesOutsideScopeFilters)
        model.directoryOnly = true
        #expect(model.unsearchableRecordCount == 1)
        model.clearScopeFilters()
        #expect(!model.hasActiveScopeFilters && model.query == "missing")
    }
}

/// The text filter over the history rows, and the text each row carries.
/// A time, a status and a directory per command, with nothing a person
/// could read the command back from or search by, is not a history.
@MainActor
struct CommandHistoryTextFilterTests {
    private func row(_ id: Int, _ text: String?) -> CommandHistoryModel.Row {
        CommandHistoryModel.Row(
            id: id, statusSymbolName: "checkmark.circle.fill", statusDescription: "succeeded",
            timestamp: "t", directoryText: "d", directoryTooltip: nil, commandText: text,
            canFillOrRun: text != nil, accessibilityLabel: "")
    }

    @Test("an empty query keeps every row, including ones whose text is gone")
    func emptyQueryKeepsAll() {
        let rows = [row(1, "ls -la"), row(2, nil), row(3, "git status")]
        #expect(CommandHistoryModel.filter(rows, query: "").map { $0.id } == [1, 2, 3])
        #expect(CommandHistoryModel.filter(rows, query: "   ").map { $0.id } == [1, 2, 3])
    }

    @Test("a query matches case-insensitively on the command text and drops textless rows")
    func queryFilters() {
        let rows = [row(1, "ls -la"), row(2, nil), row(3, "Git Status"), row(4, "git log")]
        #expect(CommandHistoryModel.filter(rows, query: "git").map { $0.id } == [3, 4])
        #expect(CommandHistoryModel.filter(rows, query: "STATUS").map { $0.id } == [3])
        #expect(CommandHistoryModel.filter(rows, query: "nothing").isEmpty)
    }
}
