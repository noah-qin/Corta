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
import CortaSFTP
import Quartz
import Testing
@testable import Corta

/// Exercise the wire protocol over two local pipes. No ssh login or network.
@MainActor
struct NativeSFTPTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var remote: URL { directory.appendingPathComponent("remote") }

    func connect() async throws -> SFTPBrowserModel {
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = remote.path
        let model = SFTPBrowserModel(host: "local.invalid", startDirectory: path) { host in
            SFTPConnection(host: host, sshExecutable: "/usr/libexec/sftp-server",
                           arguments: ["-d", path], environment: ["PATH": "/usr/bin:/bin"])
        }
        model.connect()
        await waitUntil("local SFTP server") { model.connectionState == .connected && !model.isLoading }
        try #require(model.connectionState == .connected)
        try #require(URL(fileURLWithPath: model.currentPath).resolvingSymlinksInPath().path
                     == remote.resolvingSymlinksInPath().path)
        return model
    }

    enum PartialConflict: CaseIterable, Sendable {
        case download, upload, namesInSource
    }

    @Test("Folder transfers explain how to resolve a staging conflict", arguments: PartialConflict.allCases)
    func directoryPartialRecovery(scenario: PartialConflict) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = directory.appendingPathComponent("tree")
        let server = remote.appendingPathComponent("tree")
        for folder in [local, server] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let source = (scenario == .upload ? local : server).appendingPathComponent("item")
        let destination = (scenario == .upload ? server : local).appendingPathComponent("item")
        let partialPath = SFTPTransferEngine.partialPath(for: destination.path)
        let pair = scenario == .namesInSource ? source : destination
        let partial = URL(fileURLWithPath: SFTPTransferEngine.partialPath(for: pair.path))
        let original = Data("original".utf8)
        let interrupted = Data("interrupted".utf8)
        try Data("incoming".utf8).write(to: source)
        if scenario != .namesInSource { try original.write(to: destination) }
        try interrupted.write(to: partial)

        let model = try await connect()
        defer { model.disconnect() }
        if scenario == .upload {
            #expect(model.upload([local]))
        } else {
            model.selection = ["tree"]
            model.pickDownloadDestination = { _ in .directory(self.directory) }
            model.requestDownload()
        }
        await waitUntil("folder conflict") { !model.conflictPrompts.isEmpty }
        let prompt = try #require(model.conflictPrompts.first)
        model.resolveConflict(prompt.id, choice: .overwrite)
        await waitUntil("protected partial") { model.transfers.first?.isFinished == true }
        let job = try #require(model.transfers.first)
        guard case .failed(let message, let retryable) = job.state else {
            Issue.record("Expected a folder staging conflict, got \(job.state)")
            return
        }
        let path = SFTPBrowserModel.peerText(partialPath)
        #expect(message == L10n.format("sftp.error.directoryPartialRecovery", path))
        #expect(message.contains(path))
        #expect(message != L10n.format("sftp.error.conflict", path))
        #expect(!retryable)
        #expect(try Data(contentsOf: source) == Data("incoming".utf8))
        #expect(try Data(contentsOf: partial) == interrupted)
        if scenario == .namesInSource {
            #expect(try FileManager.default.contentsOfDirectory(atPath: local.path).isEmpty)
        } else {
            #expect(try Data(contentsOf: destination) == original)
        }
    }

    @Test func coordinatedSnapshotReadsOneRevisionAndRejectsLink() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("editing.txt")
        let first = Data(repeating: 31, count: 262_144)
        let last = Data(repeating: 42, count: 262_144)
        try first.write(to: source)
        let writer = Task.detached {
            for _ in 0..<6 {
                var error: NSError?
                NSFileCoordinator().coordinate(writingItemAt: source, options: .forReplacing, error: &error) { url in
                    try? last.write(to: url, options: .atomic)
                }
                if let error { throw error }
            }
        }
        let copy = directory.appendingPathComponent("approved")
        try await RemoteEditCoordinator.makeSnapshot(from: source, at: copy, rootURL: directory)
        try await writer.value
        let snapshot = try Data(contentsOf: copy)
        #expect(snapshot == first || snapshot == last)
        #expect(try Data(contentsOf: source) == last)
        let link = directory.appendingPathComponent("redirect")
        let next = directory.appendingPathComponent("second")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        await #expect(throws: (any Error).self) {
            try await RemoteEditCoordinator.makeSnapshot(from: link, at: next, rootURL: directory)
        }
        #expect(!FileManager.default.fileExists(atPath: next.path))
    }

    @Test func finderPromisePreservesExistingFile() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source")
        let target = directory.appendingPathComponent("file.txt")
        try Data([1]).write(to: source)
        try Data([2]).write(to: target)
        try SFTPFilePromise.copyWithoutReplacing(source, to: target)
        #expect(try Data(contentsOf: target) == Data([2]))
        #expect(try Data(contentsOf: directory.appendingPathComponent("file 2.txt")) == Data([1]))
    }

    @Test func simultaneousPromisesNeverOverwriteOrPublishPartialCopies() async throws {
        let folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sources = try (1...4).map { index in
            let file = folder.appendingPathComponent("source-\(index)")
            try Data(repeating: UInt8(index), count: 65_537).write(to: file)
            return file
        }
        let target = folder.appendingPathComponent("报告.txt")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for source in sources {
                group.addTask { try SFTPFilePromise.copyWithoutReplacing(source, to: target) }
            }
            try await group.waitForAll()
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let outputs = try files.filter { $0.pathExtension == "txt" }.map { try Data(contentsOf: $0) }
        #expect(files.count == 8)
        let originals = try sources.map { try Data(contentsOf: $0) }
        #expect(Set(outputs) == Set(originals))
    }

    @Test func shareAnchorTracksScrolledSelection() {
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 300, height: 250))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: 110))
        let rows = Rows()
        table.dataSource = rows
        table.addTableColumn(NSTableColumn(identifier: .init("name")))
        scroll.documentView = table
        table.reloadData()
        #expect(SFTPQuickLook.anchor(for: table).isEmpty)
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let target = table.rect(ofRow: 1).intersection(table.visibleRect)
        #expect(!target.isEmpty && SFTPQuickLook.anchor(for: table) == target)
        table.scrollRowToVisible(19)
        #expect(SFTPQuickLook.anchor(for: table).isEmpty)
    }

    private final class Rows: NSObject, NSTableViewDataSource {
        func numberOfRows(in tableView: NSTableView) -> Int { 20 }
    }

    @Test func previewAndShareReleaseTheirOwnDownloads() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await connect()
        defer { model.disconnect(); model.removeDragStaging() }
        let file = remote.appendingPathComponent("Text.txt")
        let bytes = Data("Corta preview 中文".utf8)
        try bytes.write(to: file)
        let item = model.dragItem(for: .init(name: "Text.txt", kind: .file, size: UInt64(bytes.count),
                                             modified: nil, permissions: nil))
        let preview = SFTPQuickLook()
        model.preview = preview
        let copy = try await item.export()
        #expect(try Data(contentsOf: copy) == bytes)
        preview.preparePreview(copy, item: item)
        #expect(preview.numberOfPreviewItems(in: nil) == 1)
        let shared = try await item.export()
        let picker = preview.prepareShare(shared, item: item, model: model)
        picker.delegate?.sharingServicePicker?(picker, didChoose: nil)
        await waitUntil("cancelled picker copy removed") { !FileManager.default.fileExists(atPath: shared.path) }
        #expect(try Data(contentsOf: copy) == bytes)
        preview.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await waitUntil("closed preview removed") { !FileManager.default.fileExists(atPath: copy.path) }
        let offered = try await item.export()
        let another = preview.prepareShare(offered, item: item, model: model)
        let service = NSSharingService(title: "Fixture", image: NSImage(size: .init(width: 1, height: 1)),
                                       alternateImage: nil) {}
        let delegate = try #require(preview.sharingServicePicker(another, delegateFor: service))
        preview.disconnect()
        #expect(try Data(contentsOf: offered) == bytes)
        delegate.sharingService?(service, didShareItems: [offered])
        await waitUntil("completed share removed") { !FileManager.default.fileExists(atPath: offered.path) }
        let last = try await item.export()
        preview.preparePreview(last, item: item)
        model.disconnect()
        await waitUntil("disconnected preview removed") { !FileManager.default.fileExists(atPath: last.path) }
        #expect(preview.numberOfPreviewItems(in: nil) == 0)
        #expect(try Data(contentsOf: file) == bytes)
        await #expect(throws: (any Error).self) { try await item.export() }
    }

    @Test func dropLargeFileCancelAndRejectMissingSource() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try await connect()
        defer { model.disconnect(); model.removeDragStaging() }
        let local = directory.appendingPathComponent("data.bin")
        let bytes = Data(repeating: 42, count: 16 * 1_024 * 1_024)
        try bytes.write(to: local)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.writeObjects([local as NSURL]))
        let owner = SFTPListingTable.Coordinator(model)
        owner.path = model.currentPath
        let table = SFTPTableView()
        table.owner = owner
        let info = DropDraggingInfo(board)
        info.source = table
        #expect(owner.tableView(table, validateDrop: info, proposedRow: -1, proposedDropOperation: .on).isEmpty)
        info.source = nil
        #expect(owner.tableView(table, validateDrop: info, proposedRow: -1, proposedDropOperation: .on) == .copy)
        try #require(owner.tableView(table, acceptDrop: info, row: -1, dropOperation: .on))
        await waitUntil("upload finished") { model.transfers.first?.isFinished == true }
        let upload = try #require(model.transfers.first)
        let progress = try #require(model.transferQueue.progressByID[upload.id])
        #expect(progress.isFinished && progress.completedUnitCount == Int64(bytes.count))
        #expect(try Data(contentsOf: remote.appendingPathComponent("data.bin")) == bytes)
        let item = model.dragItem(for: .init(name: "data.bin", kind: .file, size: UInt64(bytes.count),
                                             modified: nil, permissions: nil))
        let downloaded = try await item.export()
        #expect(try Data(contentsOf: downloaded) == bytes)
        let download = try #require(model.transfers.last)
        #expect(model.transferQueue.progressByID[download.id]?.isFinished == true)
        await item.delivered(downloaded)
        try #require(model.upload([local]))
        await waitUntil("collision") { !model.conflictPrompts.isEmpty }
        let conflict = try #require(model.conflictPrompts.first)
        model.resolveConflict(conflict.id, choice: .skip)
        let next = directory.appendingPathComponent("cancel.bin")
        try bytes.write(to: next)
        try #require(model.upload([next]))
        let cancelled = try #require(model.transfers.last)
        let request = try #require(model.transferQueue.progressByID[cancelled.id])
        request.cancel()
        await waitUntil("cancelled") { model.transfers.last?.isFinished == true }
        #expect(!FileManager.default.fileExists(atPath: remote.appendingPathComponent("cancel.bin").path))
        let missing = directory.appendingPathComponent("retry.txt")
        try #require(model.upload([missing]))
        await waitUntil("unavailable source") { model.transfers.last?.isFinished == true }
        let failed = try #require(model.transfers.last)
        #expect(!failed.canRetry)
        #expect(!FileManager.default.fileExists(atPath: remote.appendingPathComponent("retry.txt").path))
    }
}
