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
import Darwin
import Testing
@testable import Corta
@testable import CortaTerminal

// MARK: - A pane's copies

extension FileDropCleanupTests {
    private func host() throws -> (CommandsTestHost, TerminalSession) {
        let host = CommandsTestHost()
        host.terminalView = TerminalView(frame: .zero)
        let session = try TerminalSession(executable: "/bin/cat", arguments: [],
            environment: ChildEnvironment.default(), size: TerminalSize(rows: 10, columns: 60),
            workingDirectory: "/")
        session.start()
        host.session = session
        return (host, session)
    }

    @Test("a refused drop removes its copy once and forgets the path before teardown")
    func rejectedCopyIsNotOwnedByThePane() throws {
        let root = try scratchRoot()
        defer { FileDropStorage.remove(root) }
        let directory = try FileDropStorage.makeDirectory(in: root)
        let file = directory.appendingPathComponent("copy")
        try Data().write(to: file)
        let writer = PasteTestWriter()
        let session = try TerminalSession(executable: "/bin/cat", seams: writer.seams)
        session.start()
        defer { session.stop() }
        let host = CommandsTestHost()
        host.session = session
        let context = try #require(host.commands.dropInputContext)
        try writer.paused(session, full: true) {
            host.commands.completeFileDrop(
                .init(urls: [file], directory: directory, failed: false, timedOut: false), context: context)
            #expect(!session.hasPendingPaste)
            #expect(host.commands.droppedCopies.isEmpty)
            try #require(!exists(directory))
        }
        // A second cleanup at pane close would remove an unrelated replacement.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        host.commands.stop()
        #expect(exists(directory))
    }

    @Test("a warning answered after pane teardown cannot remove the same directory twice")
    func lateDropAnswer() throws {
        let root = try scratchRoot()
        defer { FileDropStorage.remove(root) }
        let directory = try FileDropStorage.makeDirectory(in: root)
        let file = directory.appendingPathComponent("a\u{202E}b")
        try Data().write(to: file)
        let (host, session) = try host()
        defer { session.stop() }
        let context = try #require(host.commands.dropInputContext)
        var closed = false
        host.commands.pasteWarningAnswer = { [weak host] _ in
            host?.didTeardown = true
            host?.commands.stop()
            #expect(!exists(directory))
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                closed = true
            } catch {
                Issue.record(error)
            }
            return false
        }
        host.commands.completeFileDrop(
            .init(urls: [file], directory: directory, failed: false, timedOut: false), context: context)
        #expect(closed)
        #expect(exists(directory))
        #expect(!session.hasPendingInput)
    }

    @Test("closing a pane removes its own copies and no other pane's")
    func closingAPane() throws {
        let root = try scratchRoot()
        defer { FileDropStorage.remove(root) }
        let (first, firstSession) = try host()
        let (second, secondSession) = try host()
        defer { firstSession.stop(); secondSession.stop() }
        func drop(on host: CommandsTestHost) throws -> URL {
            let directory = try FileDropStorage.makeDirectory(in: root)
            let file = FileDropStorage.destination(in: directory).appendingPathComponent("copy")
            try Data().write(to: file)
            host.commands.completeFileDrop(.init(urls: [file], directory: directory, failed: false, timedOut: false),
                context: try #require(host.commands.dropInputContext))
            return directory
        }
        let mine = try drop(on: first), theirs = try drop(on: second)
        #expect(first.commands.droppedCopies == [mine])
        #expect(exists(mine) && exists(theirs))
        first.commands.stop()
        #expect(!exists(mine))
        #expect(exists(theirs))
    }

    /// AppKit resolves this app's pasteboard promises on the way out. A dragged
    /// SFTP row's was one nobody could keep: ⌘Q never returned.
    @Test("asking to quit lets go of a promise on the drag pasteboard")
    func quitDropsDragPromises() {
        let pasteboard = AppPasteboard.drag
        #expect(pasteboard.name != .drag && pasteboard.name != .general)
        #expect(AppPasteboard.clipboard.name != .general && pasteboard.name != AppPasteboard.clipboard.name)
        guard pasteboard.name != .drag && pasteboard.name != .general else { return }
        pasteboard.clearContents()
        pasteboard.setString("promise", forType: .string)
        #expect(AppDelegate().applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        #expect(pasteboard.string(forType: .string) == nil)
    }

    @Test("a user's own dropped file is used where it is and survives the pane")
    func originalsStay() throws {
        let root = try scratchRoot()
        defer { FileDropStorage.remove(root) }
        let original = root.appendingPathComponent("original")
        try Data("mine".utf8).write(to: original)
        let (host, session) = try host()
        defer { session.stop() }
        host.commands.completeFileDrop(.init(urls: [original], directory: nil, failed: false, timedOut: false),
            context: try #require(host.commands.dropInputContext))
        #expect(host.commands.droppedCopies.isEmpty)
        host.commands.stop()
        #expect(try String(contentsOf: original, encoding: .utf8) == "mine")
    }

    // MARK: - Settings

    @Test("Local Data shows the space in the background, and Clean Now gives it back")
    func settingsRow() async throws {
        let directory = try FileDropStorage.makeDirectory()
        defer { FileDropStorage.remove(directory) }
        try Data(count: 1 << 20).write(
            to: FileDropStorage.destination(in: directory).appendingPathComponent("copy"))
        let model = SettingsModel()
        model.refreshDroppedCopiesStatus()
        #expect(model.droppedCopiesStatus.message == L10n.text("settings.status.droppedCopiesMeasuring"),
            "the page draws before the walk finishes")
        await waitUntil("measured") { model.droppedCopiesStatus.actionTitle != nil }
        #expect(model.droppedCopiesStatus.actionTitle == L10n.text("settings.action.cleanNow"))
        #expect(exists(directory), "being received: only Clean Now's walk decides, and it has not run")
        FileDropStorage.release(directory)
        model.cleanDroppedCopies()
        await waitUntil("cleaned") { !exists(directory) }
        await waitUntil("re-measured") {
            model.droppedCopiesStatus.message != L10n.text("settings.status.droppedCopiesMeasuring")
        }
    }

    @Test("Local Data is found by search and writes nothing to the config file")
    func settingsSearchAndStore() {
        #expect(SettingsView.Category.privacy.matches("dropped"))
        #expect(SettingsView.Category.privacy.matches("local data"))
        let before = ConfigurationStore.shared.configuration
        let model = SettingsModel()
        model.refreshDroppedCopiesStatus()
        #expect(ConfigurationStore.shared.configuration == before)
    }
}
