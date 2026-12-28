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
import Quartz
import UniformTypeIdentifiers

/// Export only on an explicit request. Use the same private staging,
/// transfer queue and connection-generation checks as a Finder download.
@MainActor
final class SFTPQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate, NSSharingServicePickerDelegate {
    private var url: URL?
    private var cleanup: (@Sendable (URL) async -> Void)?
    private var pendingPreview: Task<Void, Never>?
    private var pendingExport: Task<Void, Never>?
    private weak var sourceTable: NSTableView?
    private var picker: NSSharingServicePicker?
    private var pendingShare: ShareLease?

    func selectionChanged(_ entry: SFTPBrowserModel.Entry?, model: SFTPBrowserModel, table: NSTableView) {
        pendingPreview?.cancel()
        pendingExport?.cancel()
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
            panel.isVisible, panel.dataSource === self else { return }
        guard let entry, entry.kind == .file else { panel.close(); return }
        present(entry, model: model, table: table, share: false, replacing: true)
    }

    func present(_ entry: SFTPBrowserModel.Entry, model: SFTPBrowserModel, table: NSTableView,
                 share: Bool, replacing: Bool = false) {
        if !share, !replacing, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
            panel.isVisible, panel.dataSource === self {
            panel.close()
            return
        }
        guard entry.kind == .file, SFTPBrowserModel.isPlainEntryName(entry.name) else { return }
        if share { pendingExport?.cancel() } else { pendingPreview?.cancel() }
        model.preview = self
        let item = model.dragItem(for: entry)
        let generation = model.connectionGeneration
        let directory = model.currentPath
        let download = Task { [weak self, weak table, weak model] in
            do {
                let file = try await item.export()
                guard !Task.isCancelled, let self, let table, table.window != nil,
                    model?.connectionGeneration == generation, model?.connectionState == .connected,
                    model?.currentPath == directory, model?.selection == [entry.id],
                    let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink != true else {
                    await item.delivered(file)
                    return
                }
                var retained = item
                if let folder = model?.retainExport(file) {
                    retained.delivered = { _ in FileDropStorage.remove(folder) }
                }
                await self.display(file, retained: retained, table: table, share: share, replacing: replacing)
            } catch {
                if !Task.isCancelled {
                    model?.receptionError = error.localizedDescription
                    if replacing, let self, let panel = QLPreviewPanel.shared(), panel.dataSource === self {
                        panel.close()
                    }
                }
            }
        }
        if share { pendingExport = download } else { pendingPreview = download }
    }

    private func display(_ file: URL, retained: SFTPDragItem, table: NSTableView,
                         share: Bool, replacing: Bool) async {
        if share {
            let picker = prepareShare(file, item: retained)
            let anchor = Self.anchor(for: table)
            guard !anchor.isEmpty else { discardShare(); return }
            picker.show(relativeTo: anchor, of: table, preferredEdge: .maxY)
        } else if replacing {
            guard let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else {
                await retained.delivered(file)
                return
            }
            preparePreview(file, item: retained)
            panel.reloadData()
        } else {
            sourceTable = table
            table.window?.makeFirstResponder(table)
            show(file, item: retained)
        }
    }

    static func anchor(for table: NSTableView) -> NSRect {
        let visible = table.visibleRect
        let row = table.selectedRow
        guard row >= 0, row < table.numberOfRows else { return .zero }
        let rect = table.rect(ofRow: row).intersection(visible)
        return rect.isEmpty ? .zero : rect
    }

    func prepareShare(_ file: URL, item: SFTPDragItem) -> NSSharingServicePicker {
        discardShare()
        let picker = NSSharingServicePicker(items: [file])
        pendingShare = ShareLease(file: file, item: item)
        self.picker = picker
        picker.delegate = self
        return picker
    }

    func sharingServicePicker(_ sender: NSSharingServicePicker, didChoose service: NSSharingService?) {
        guard sender === picker else { return }
        if let service {
            pendingShare?.handOff(to: service)
        } else {
            pendingShare?.finish()
        }
        discardShare()
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        delegateFor sharingService: NSSharingService
    ) -> (any NSSharingServiceDelegate)? {
        guard sharingServicePicker === picker, let share = pendingShare else { return nil }
        share.handOff(to: sharingService)
        return share
    }

    private func discardShare() {
        pendingShare?.cancelIfUnchosen()
        pendingShare = nil
        picker = nil
    }

    func disconnect() {
        pendingExport?.cancel()
        pendingPreview?.cancel()
        discardShare()
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self {
            panel.close()
        }
        clear()
    }

    func preparePreview(_ file: URL, item: SFTPDragItem) {
        clear()
        url = file
        cleanup = item.delivered
    }

    private func show(_ file: URL, item: SFTPDragItem) {
        preparePreview(file, item: item)
        guard let panel = QLPreviewPanel.shared() else { clear(); return }
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        if panel.dataSource === self { panel.reloadData() }
    }

    func begin(_ panel: QLPreviewPanel) {
        panel.delegate = self
        panel.dataSource = self
        panel.reloadData()
    }

    func end(_ panel: QLPreviewPanel) {
        pendingPreview?.cancel()
        sourceTable = nil
        if panel.delegate === self { panel.delegate = nil }
        if panel.dataSource === self { panel.dataSource = nil }
        clear()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        url as NSURL?
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, let table = sourceTable, table.window != nil,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              event.keyCode == 125 || event.keyCode == 126 else { return false }
        table.keyDown(with: event)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        pendingPreview?.cancel()
        sourceTable = nil
        clear()
    }

    private func clear() {
        if let url, let cleanup { Task { await cleanup(url) } }
        url = nil
        cleanup = nil
    }

    isolated deinit {
        pendingPreview?.cancel()
        pendingExport?.cancel()
        discardShare()
        clear()
    }
}

/// Sharing services can outlive both the picker and the originating window.
@MainActor
private final class ShareLease: NSObject, NSSharingServiceDelegate {
    private static var leases: [URL: ShareLease] = [:]
    private let file: URL
    private let item: SFTPDragItem
    private var deadline: Task<Void, Never>?

    private var finished = false

    init(file: URL, item: SFTPDragItem) {
        self.file = file
        self.item = item
    }

    func handOff(to service: NSSharingService) {
        guard !finished else { return }
        service.delegate = self
        guard deadline == nil else { return }
        Self.leases[file] = self
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            self?.finish()
        }
    }

    func cancelIfUnchosen() {
        if deadline == nil { finish() }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { finish() }

    func sharingService(
        _ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error
    ) { finish() }

    func finish() {
        guard !finished else { return }
        finished = true
        if Self.leases[file] === self { Self.leases[file] = nil }
        deadline?.cancel()
        Task { [item, file] in await item.delivered(file) }
    }
}

/// The provider advertises a promise without exposing a local URL at hover.
nonisolated final class SFTPFilePromise: NSObject, NSFilePromiseProviderDelegate, Sendable {
    private let item: SFTPDragItem
    init(_ item: SFTPDragItem) { self.item = item }

    static func provider(for item: SFTPDragItem) -> NSFilePromiseProvider {
        let delegate = SFTPFilePromise(item)
        let type = UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: delegate)
        provider.userInfo = delegate
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        item.name
    }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let completion = Completion(reply: completionHandler)
        Task.detached { [item] in
            do {
                let source = try await item.export()
                do {
                    try Self.copyWithoutReplacing(source, to: url)
                    completion.reply(nil)
                } catch { completion.reply(error) }
                await item.delivered(source)
            } catch { completion.reply(error) }
        }
    }

    static func copyWithoutReplacing(_ source: URL, to target: URL) throws {
        // Copy once, then publish the complete file on the same volume.
        // Finder and other simultaneous promises may claim a name mid-copy.
        let manager = FileManager.default
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("payload")
        try manager.copyItem(at: source, to: staged)
        let base = target.deletingPathExtension().lastPathComponent
        let ext = target.pathExtension.isEmpty ? "" : "." + target.pathExtension
        for index in 1...999 {
            let file = index == 1 ? target : target.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(index)\(ext)")
            if renamex_np(staged.path, file.path, UInt32(RENAME_EXCL)) == 0 { return }
            let failure = errno
            guard failure == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    // AppKit's promise completion is invoked once on the file operation queue.
    private struct Completion: @unchecked Sendable { let reply: (Error?) -> Void }
}
