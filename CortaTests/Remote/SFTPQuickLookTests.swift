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
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Corta

@MainActor
struct SFTPQuickLookTests {
    private let bytes = Data("synthetic contents".utf8)

    private func browser(isPrivate: Bool = false) async -> SFTPBrowserModel {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("sample.txt", size: UInt64(bytes.count))]
        fake.onTransfer = { [bytes] call, _ in
            try bytes.write(to: URL(fileURLWithPath: call.localPath))
        }
        let model = await connectedModel(fake: fake)
        model.isPrivate = isPrivate
        await model.entryPreparation?.value
        model.selection = ["sample.txt"]
        return model
    }

    /// No picker is displayed. The test drives AppKit's delegate methods
    /// explicitly, including a read after the originating browser has gone.
    private func service() -> NSSharingService {
        NSSharingService(title: "Test", image: NSImage(size: NSSize(width: 1, height: 1)), alternateImage: nil) {
            Issue.record("Unexpected invocation of the share handler")
        }
    }

    private func choose(_ service: NSSharingService, in picker: NSSharingServicePicker, choiceFirst: Bool = false) {
        if choiceFirst { picker.delegate?.sharingServicePicker?(picker, didChoose: service) }
        service.delegate = picker.delegate?.sharingServicePicker?(picker, delegateFor: service)
        if !choiceFirst { picker.delegate?.sharingServicePicker?(picker, didChoose: service) }
        #expect(service.delegate != nil)
    }

    @Test("Only managed editing is restricted in a private browser", arguments: [false, true])
    func explicitExports(isPrivate: Bool) async throws {
        let model = await browser(isPrivate: isPrivate)
        defer { model.disconnect(); model.removeDragStaging() }
        let entry = try #require(model.selectedEntries.first)
        var edited: [String] = []
        model.onEditFile = { edited.append($0.name) }
        model.requestEdit()
        #expect(edited == (isPrivate ? [] : [entry.name]))

        let owner = SFTPListingTable.Coordinator(model)
        owner.path = model.currentPath
        owner.rows = [entry]
        let table = SFTPTableView()
        let provider = try #require(owner.tableView(table, pasteboardWriterForRow: 0) as? NSFilePromiseProvider)
        let promise = try #require(provider.userInfo as? SFTPFilePromise)
        #expect(model.transfers.isEmpty)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let error = await withCheckedContinuation { reply in
            promise.filePromiseProvider(provider, writePromiseTo: destination) { @Sendable error in
                reply.resume(returning: error)
            }
        }
        #expect(error == nil)
        #expect(try Data(contentsOf: destination) == bytes)
        await waitUntil("drop delivered") { model.dragStagingDirectories.isEmpty }

        // An unattached table exercises both explicit requests through the
        // queue without opening Quick Look or a system picker.
        for share in [false, true] {
            let previous = model.transfers.count
            owner.preview.present(entry, model: model, table: table, share: share)
            await waitUntil("export discarded for a detached table") {
                model.transfers.count == previous + 1 && model.dragStagingDirectories.isEmpty
            }
            guard case .done = model.transfers.last?.state else {
                Issue.record("The explicit request did not complete a download")
                return
            }
        }
    }

    enum Handoff: CaseIterable, Sendable {
        case closeBeforeCopy, closeAfterCopy, occupiedDestination, missingParent, itemProvider
    }

    @Test("A drop keeps only its own file until the receiver finishes",
          arguments: [false, true], Handoff.allCases)
    func closeDuringHandoff(isPrivate: Bool, handoff: Handoff) async throws {
        let model = await browser(isPrivate: isPrivate)
        defer { model.disconnect(); model.removeDragStaging() }
        let original = model.dragItem(for: try #require(model.selectedEntries.first))
        let other = try await original.export()
        let source = Mutex<URL?>(nil)
        let deliveries = Mutex<[URL]>([])
        let item = SFTPDragItem(name: original.name) {
            let file = try await original.download()
            source.withLock { $0 = file.url }
            // Force browser teardown between a completed download and its
            // handoff without racing the scheduler or actually opening Finder.
            if handoff != .closeAfterCopy {
                await MainActor.run {
                    model.disconnect()
                    model.removeDragStaging()
                }
                #expect(!FileManager.default.fileExists(atPath: other.path))
            }
            return file
        } delivered: { url in
            await original.delivered(url)
            deliveries.withLock { $0.append(url) }
        }

        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = handoff == .missingParent ? root.appendingPathComponent("absent") : root
        let destination = parent.appendingPathComponent(item.name)
        let existing = Data("already there".utf8)
        if handoff == .itemProvider {
            let answer = await withCheckedContinuation { reply in
                _ = item.itemProvider().loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, _ in
                    reply.resume(returning: url.flatMap { try? Data(contentsOf: $0) })
                }
            }
            #expect(answer == bytes)
        } else {
            if handoff == .occupiedDestination { try existing.write(to: destination) }
            try await checkPromise(item, to: destination, missingParent: handoff == .missingParent)
        }
        let url = try #require(source.withLock { $0 })
        await waitUntil("only the promised file was delivered and released") {
            deliveries.withLock { $0 == [url] } && !FileManager.default.fileExists(atPath: url.path)
        }
        #expect(FileManager.default.fileExists(atPath: other.path) == (handoff == .closeAfterCopy))
        model.disconnect()
        model.removeDragStaging()
        #expect(!FileManager.default.fileExists(atPath: other.path))
        try verifyCopy(handoff, destination: destination, existing: existing)
    }

    private func verifyCopy(_ handoff: Handoff, destination: URL, existing: Data) throws {
        let root = destination.deletingLastPathComponent()
        if handoff == .missingParent {
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        } else if handoff == .occupiedDestination {
            #expect(try Data(contentsOf: destination) == existing)
            #expect(try Data(contentsOf: root.appendingPathComponent("sample 2.txt")) == bytes)
        } else if handoff != .itemProvider {
            #expect(try Data(contentsOf: destination) == bytes)
        }
    }

    private func checkPromise(_ item: SFTPDragItem, to destination: URL, missingParent: Bool) async throws {
        let provider = SFTPFilePromise.provider(for: item)
        let writer = try #require(provider.userInfo as? SFTPFilePromise)
        let error = await withCheckedContinuation { reply in
            writer.filePromiseProvider(provider, writePromiseTo: destination) { @Sendable error in
                reply.resume(returning: error)
            }
        }
        if missingParent {
            #expect(error != nil)
        } else {
            #expect(error == nil)
        }
    }

    @Test("Cancelling a picker leaves Quick Look readable until it closes", arguments: [false, true])
    func cancelledPicker(isPrivate: Bool) async throws {
        let model = await browser(isPrivate: isPrivate)
        defer { model.disconnect(); model.removeDragStaging() }
        let item = model.dragItem(for: try #require(model.selectedEntries.first))
        let preview = SFTPQuickLook()
        let visible = try await item.export()
        preview.preparePreview(visible, item: item)
        let shared = try await item.export()
        let picker = preview.prepareShare(shared, item: item, model: model)
        picker.delegate?.sharingServicePicker?(picker, didChoose: nil)
        await waitUntil("cancelled copy removed") { !FileManager.default.fileExists(atPath: shared.path) }
        #expect(try Data(contentsOf: visible) == bytes)
        preview.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await waitUntil("closed preview removed") { !FileManager.default.fileExists(atPath: visible.path) }
    }

    @Test("Repeated shares to one service finish independently, even in reverse order")
    func overlappingShares() async throws {
        let model = await browser()
        defer { model.disconnect(); model.removeDragStaging() }
        var item = model.dragItem(for: try #require(model.selectedEntries.first))
        let deliveries = Mutex<[URL]>([])
        let delivered = item.delivered
        item.delivered = { file in
            deliveries.withLock { $0.append(file) }
            await delivered(file)
        }
        let preview = SFTPQuickLook()
        let target = service()
        let first = try await item.export()
        let old = preview.prepareShare(first, item: item, model: model)
        choose(target, in: old)
        let second = try await item.export()
        let next = preview.prepareShare(second, item: item, model: model)
        old.delegate?.sharingServicePicker?(old, didChoose: nil)
        choose(target, in: next, choiceFirst: true)
        #expect(first != second)
        #expect(try Data(contentsOf: first) == bytes)
        #expect(try Data(contentsOf: second) == bytes)
        target.delegate?.sharingService?(target, didFailToShareItems: [second], error: CancellationError())
        target.delegate?.sharingService?(target, didShareItems: [second])
        await waitUntil("failed copy removed") { !FileManager.default.fileExists(atPath: second.path) }
        #expect(try Data(contentsOf: first) == bytes)
        target.delegate?.sharingService?(target, didShareItems: [first as NSURL, first])
        await waitUntil("completed copy removed") { !FileManager.default.fileExists(atPath: first.path) }
        #expect(deliveries.withLock { $0 } == [second, first])
        #expect(model.dragStagingDirectories.isEmpty)
    }

    @Test("A selected service can read after the private window closes")
    func delayedReadAfterClose() async throws {
        let target = service()
        let shared: URL
        do {
            let model = await browser(isPrivate: true)
            let item = model.dragItem(for: try #require(model.selectedEntries.first))
            let preview = SFTPQuickLook()
            model.preview = preview
            shared = try await item.export()
            choose(target, in: preview.prepareShare(shared, item: item, model: model))
            let other = try await item.export()
            model.disconnect()
            model.removeDragStaging()
            #expect(!FileManager.default.fileExists(atPath: other.path))
        }
        #expect(try Data(contentsOf: shared) == bytes)
        target.delegate?.sharingService?(target, didShareItems: [shared])
        await waitUntil("service finished after close") { !FileManager.default.fileExists(atPath: shared.path) }
    }

    @Test("Releasing a service without a result leaves the browser responsible for cleanup")
    func missingCompletion() async throws {
        let model = await browser()
        defer { model.disconnect(); model.removeDragStaging() }
        let item = model.dragItem(for: try #require(model.selectedEntries.first))
        let preview = SFTPQuickLook()
        let file = try await item.export()
        autoreleasepool {
            let target = service()
            choose(target, in: preview.prepareShare(file, item: item, model: model))
            #expect((try? Data(contentsOf: file)) == bytes)
        }
        #expect(try Data(contentsOf: file) == bytes)
        model.removeDragStaging()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("A choice without a delegate keeps browser teardown as its fallback")
    func unobservedShare() async throws {
        let model = await browser()
        defer { model.disconnect(); model.removeDragStaging() }
        let item = model.dragItem(for: try #require(model.selectedEntries.first))
        let preview = SFTPQuickLook()
        model.preview = preview
        let shared = try await item.export()
        let picker = preview.prepareShare(shared, item: item, model: model)
        picker.delegate?.sharingServicePicker?(picker, didChoose: service())
        let next = try await item.export()
        let replacement = preview.prepareShare(next, item: item, model: model)
        replacement.delegate?.sharingServicePicker?(replacement, didChoose: nil)
        await waitUntil("next picker cancelled") { !FileManager.default.fileExists(atPath: next.path) }
        model.disconnect()
        #expect(try Data(contentsOf: shared) == bytes)
        model.removeDragStaging()
        #expect(!FileManager.default.fileExists(atPath: shared.path))
    }
}

extension SFTPQuickLookTests {
    @Test("Preview and Share follow the current single regular file selection")
    func previewAndShareMenu() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [
            makeEntry("regular"), makeEntry("folder", permissions: 0o040755),
            makeEntry("link", permissions: 0o120777),
        ]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        await model.entryPreparation?.value
        let owner = SFTPListingTable.Coordinator(model)
        owner.rows = Array(model.listedEntries)
        let table = SFTPTableView()
        table.owner = owner
        table.dataSource = owner
        table.delegate = owner
        table.allowsMultipleSelection = true
        table.reloadData()
        let file = try #require(owner.rows.firstIndex { $0.name == "regular" })
        let folder = try #require(owner.rows.firstIndex { $0.name == "folder" })
        let link = try #require(owner.rows.firstIndex { $0.name == "link" })
        for rows in [[file], [folder], [link], [file, folder], [file]] {
            table.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
            let menu = try #require(table.contextMenu(forRow: rows[0]))
            for key in ["preview", "share"] {
                let item = try #require(menu.items.first { $0.representedObject as? String == key })
                #expect(item.isEnabled == (rows == [file]))
            }
        }
        #expect(model.transfers.isEmpty)
    }
}
