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
@testable import CortaTerminal

extension PasteDeliveryTests {
    @Test("Cancelling production paste through the shortcut, menus and Services writes no input")
    func cancelledNativePastes() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let text = "sample"
        try #require(board.setString(text, forType: .string))
        let writer = PasteTestWriter()
        let session = try TerminalSession(executable: "/bin/cat", seams: writer.seams)
        session.start()
        defer { session.stop() }
        let host = CommandsTestHost(pasteboard: board)
        host.session = session
        let view = TerminalView(frame: .zero)
        host.terminalView = view
        host.commands.installNativeIntegrations(on: view)
        host.protectedDestination = .connected("api", .production)
        var prompts = 0
        host.commands.pasteWarningAnswer = { _ in prompts += 1; return false }
        let shortcut = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "v", charactersIgnoringModifiers: "v",
            isARepeat: false, keyCode: 9))

        try writer.paused(session, full: false) {
            view.keyDown(with: shortcut)
            #expect(prompts == 1)
            view.paste(nil)
            #expect(prompts == 2)
            host.commands.paste(nil)
            #expect(prompts == 3)
            #expect(view.readSelection(from: board))
            #expect(prompts == 4)
            #expect(!session.hasPendingInput)
        }
        #expect(writer.chunks.isEmpty)

        host.protectedDestination = nil
        view.paste(nil)
        session.waitForQueuedWrites()
        #expect(prompts == 4)
        #expect(writer.chunks.flatMap { $0 } == Array(text.utf8))
    }

    @Test("Cancelling a production drop or losing protection during review releases the copy without typing its path",
          arguments: [false, true])
    func rejectedProductionDrop(targetChanged: Bool) throws {
        let root = try makeTempDirectory()
        defer { FileDropStorage.remove(root) }
        let directory = try FileDropStorage.makeDirectory(in: root.appendingPathComponent("drops"))
        let file = FileDropStorage.destination(in: directory).appendingPathComponent("sample.txt")
        try Data("synthetic drop".utf8).write(to: file)
        let writer = PasteTestWriter()
        let session = try TerminalSession(executable: "/bin/cat", seams: writer.seams)
        session.start()
        defer { session.stop() }
        let host = CommandsTestHost()
        host.session = session
        host.protectedDestination = .connected("api", .production)
        let context = try #require(host.commands.dropInputContext)
        var prompts = 0
        host.commands.pasteWarningAnswer = { [weak host] _ in
            prompts += 1
            if targetChanged { host?.protectedDestination = nil }
            return targetChanged
        }
        try writer.paused(session, full: false) {
            host.commands.completeFileDrop(
                .init(urls: [file], directory: directory, failed: false, timedOut: false), context: context)
            #expect(prompts == 1)
            #expect(!session.hasPendingInput)
        }
        #expect(writer.chunks.isEmpty)
        #expect(host.commands.droppedCopies.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("A paste scanned for an ordinary pane cannot arrive after it becomes protected")
    func destinationChangesDuringScan() async throws {
        let (host, session) = try live()
        defer { session.stop() }
        let log = Log()
        host.commands.pasteWarningAnswer = { _ in
            Issue.record("The old request should have been discarded before review")
            return true
        }
        paste(String(repeating: "a", count: Paste.synchronousScanLimit + 1), into: host, log: log)
        let scan = try #require(host.commands.pasteScan)
        host.protectedDestination = .connected("api", .production)
        await scan.task.value
        #expect(log.discarded == 1)
        #expect(log.sent == 0)
    }
}

@MainActor
struct V2WriteConfirmationHistoryTests {
    @Test("Run cannot fill or submit a command that disappeared after the history row was drawn")
    func missingHistoryRecordWritesNothing() {
        let model = CommandHistoryModel()
        model.noteShownCommandWidth(500, id: 1)
        var writes: [String] = []
        let actions = CommandHistoryModel.RunActions(
            readCommand: { _ in nil },
            fill: { writes.append($0); return true },
            fillAndRun: { writes.append($0 + "\r"); return true },
            showToast: { _ in })
        let outcome = model.performRun(id: 1, shown: "echo sample", actions: actions)
        #expect(outcome == .unavailable)
        #expect(writes.isEmpty)
    }

    @Test("A matching history ID in another pane cannot reuse the first row's measured width for Run")
    func retargetedHistoryNeedsItsOwnMeasurement() {
        let model = CommandHistoryModel()
        let original = TerminalPaneViewController()
        let replacement = TerminalPaneViewController()
        model.pane = original
        model.noteShownCommandWidth(500, id: 1)
        model.pane = replacement
        let text = "echo sample"
        var submissions = 0
        let actions = CommandHistoryModel.RunActions(
            readCommand: { _ in text },
            fill: { _ in true },
            fillAndRun: { _ in submissions += 1; return true },
            showToast: { _ in })
        let outcome = model.performRun(id: 1, shown: text, actions: actions)
        #expect(outcome != .ran)
        #expect(submissions == 0)
    }
}
