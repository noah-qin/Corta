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

/// A pane with a live session, one drop in flight, for a second drop to meet.
@MainActor
private struct ReceivingPane {
    let host = CommandsTestHost()
    let session: TerminalSession
    let directory: URL
    private let earlier: Completion

    @MainActor private final class Completion { var done = false }
    var isCompleted: Bool { earlier.done }

    init(in root: URL) throws {
        directory = try FileDropStorage.makeDirectory(in: root)
        host.terminalView = TerminalView(frame: .zero)
        session = try TerminalSession(executable: "/bin/cat", arguments: [],
            environment: ChildEnvironment.default(), size: TerminalSize(rows: 10, columns: 60),
            workingDirectory: "/")
        session.start()
        host.session = session
        let completion = Completion()
        earlier = completion
        let request = FileDropRequest(count: 1, directory: directory) { _ in completion.done = true }
        request.receive(LatePromiseReceiver(names: ["slow"]),
            at: FileDropStorage.destination(in: directory), index: 0)
        request.seal()
        host.commands.fileDropRequest = request
    }
}

extension FileDropTests {
    /// Clean Now is in another window: it must not take the files out from
    /// under a warning still asking whether to name them.
    @Test("a dropped copy stays pinned while its warning is open, and is released once sent")
    func copyPinnedThroughTheWarning() throws {
        let root = scratchRoot()
        defer { FileDropStorage.remove(root) }
        let directory = try FileDropStorage.makeDirectory(in: root)
        let file = directory.appendingPathComponent("name\nwith a line")
        try Data().write(to: file)
        let host = CommandsTestHost()
        host.terminalView = TerminalView(frame: .zero)
        let session = try TerminalSession(executable: "/bin/cat", arguments: [],
            environment: ChildEnvironment.default(), size: TerminalSize(rows: 10, columns: 60),
            workingDirectory: "/")
        defer { session.stop() }
        session.start()
        host.session = session
        var survived = false
        // Named with a concealed scalar, so it warns under any `?2004`.
        let named = directory.appendingPathComponent("a\u{202E}b")
        try Data().write(to: named)
        host.commands.pasteWarningAnswer = { _ in
            FileDropStorage.removeUnpinned(in: [root])
            survived = FileManager.default.fileExists(atPath: named.path)
            return true
        }
        host.commands.completeFileDrop(.init(urls: [named], directory: directory,
            failed: false, timedOut: false), context: try #require(host.commands.dropInputContext))
        #expect(survived)
        // Sent: an ordinary finished copy now, for Clean Now to take.
        FileDropStorage.removeUnpinned(in: [root])
        #expect(!FileManager.default.fileExists(atPath: named.path))
    }

    @Test("a new drop replaces one still arriving, and says so")
    func newDropReplacesEarlier() async throws {
        let root = scratchRoot()
        defer { FileDropStorage.remove(root) }
        let pane = try ReceivingPane(in: root)
        defer { pane.session.stop() }
        let item = NSPasteboardItem()
        let file = root.appendingPathComponent("next")
        try Data("next".utf8).write(to: file)
        item.setString(file.absoluteString, forType: .fileURL)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([item])

        #expect(pane.host.commands.receiveFileDrop(pasteboard))

        #expect(!FileManager.default.fileExists(atPath: pane.directory.path))
        #expect(pane.host.terminalView.toastLayer != nil)
        await waitUntil("the new drop finished") { pane.host.commands.fileDropRequest == nil }
        #expect(!pane.isCompleted)
        #expect(try Data(contentsOf: file) == Data("next".utf8))
    }

    @Test("a source moved after the drag began is reported and omitted", arguments: [false, true])
    func movedDirectSource(mixed: Bool) async throws {
        let root = scratchRoot()
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("old 'name'")
        let moved = root.appendingPathComponent("moved")
        let file = root.appendingPathComponent("one file")
        let directory = root.appendingPathComponent("目录", isDirectory: true)
        let link = root.appendingPathComponent("directory link")
        try Data("source".utf8).write(to: source)
        try Data("keep".utf8).write(to: file)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: link, withDestinationURL: directory)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let items = mixed ? [file, source, link, directory] : [source]
        #expect(pasteboard.writeObjects(items.map { $0 as NSURL }))
        try manager.moveItem(at: source, to: moved)
        var result: FileDropRequest.Result?
        let request = try #require(FileDropRequest.start(pasteboard) { result = $0 })
        await waitUntil("direct URLs checked") { result != nil }
        let received = try #require(result)
        #expect(received.failed)
        #expect(!received.timedOut)
        #expect(received.directory == nil)
        #expect(received.notice == L10n.text(mixed ? "drop.partial" : "drop.failed"))
        #expect(received.urls.map(\.path) == (mixed ? [file.path, link.path, directory.path] : []))
        #expect(try Data(contentsOf: moved) == Data("source".utf8))
        #expect(try Data(contentsOf: file) == Data("keep".utf8))
        #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == directory.path)
        withExtendedLifetime(request) {}
    }

    @Test("a drop that cannot start leaves the one still arriving alone")
    func failedDropKeepsEarlier() throws {
        let root = scratchRoot()
        defer { FileDropStorage.remove(root) }
        let pane = try ReceivingPane(in: root)
        defer { pane.session.stop(); pane.host.commands.stop() }
        let earlier = pane.host.commands.fileDropRequest
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("not a file", forType: .string)

        #expect(!pane.host.commands.receiveFileDrop(pasteboard))

        #expect(pane.host.commands.fileDropRequest === earlier)
        #expect(pane.host.terminalView.toastLayer != nil)
        #expect(FileManager.default.fileExists(atPath: pane.directory.path))
    }

    @Test func replacedDropAfterForegroundGroupChangeCleansBothCopies() throws {
        let root = scratchRoot()
        defer { FileDropStorage.remove(root) }
        let pane = try ReceivingPane(in: root)
        defer { pane.session.stop(); pane.host.commands.stop() }
        let secondDirectory = try FileDropStorage.makeDirectory(in: root)
        let secondFile = secondDirectory.appendingPathComponent("second")
        try Data("second".utf8).write(to: secondFile)
        let current = try #require(pane.host.commands.dropInputContext)
        let stale = FileDropInputContext(session: current.session, foregroundGroup: current.foregroundGroup + 1)

        // Cancelling the earlier request cleans its directory; a stale foreground group
        // on the completing drop cleans the second copy without touching the PTY or droppedCopies.
        pane.host.commands.fileDropRequest?.cancel()
        pane.host.commands.fileDropRequest = nil
        pane.host.commands.completeFileDrop(
            .init(urls: [secondFile], directory: secondDirectory, failed: false, timedOut: false),
            context: stale)

        #expect(!FileManager.default.fileExists(atPath: pane.directory.path))
        #expect(!FileManager.default.fileExists(atPath: secondDirectory.path))
        #expect(pane.host.commands.droppedCopies.isEmpty)
        #expect(pane.host.terminalView.toastLayer != nil)
        #expect(!pane.session.hasPendingInput)
    }
}
