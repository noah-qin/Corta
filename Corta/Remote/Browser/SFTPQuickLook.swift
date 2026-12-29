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
import ObjectiveC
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
    private var pendingShare: SFTPShareDelegate.Share?
    private var chosenService: ObjectIdentifier?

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
                    let model, model.connectionGeneration == generation, model.connectionState == .connected,
                    model.currentPath.utf8.elementsEqual(directory.utf8), model.selection == [entry.id],
                    let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink != true else {
                    await item.delivered(file)
                    return
                }
                await self.display(file, item: item, table: table, shareFrom: share ? model : nil,
                                   replacing: replacing)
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

    private func display(_ file: URL, item: SFTPDragItem, table: NSTableView,
                         shareFrom model: SFTPBrowserModel?, replacing: Bool) async {
        if let model {
            let picker = prepareShare(file, item: item, model: model)
            let anchor = Self.anchor(for: table)
            guard !anchor.isEmpty else { discardShare(); return }
            picker.show(relativeTo: anchor, of: table, preferredEdge: .maxY)
        } else if replacing {
            guard let panel = QLPreviewPanel.shared(), panel.isVisible, panel.dataSource === self else {
                await item.delivered(file)
                return
            }
            preparePreview(file, item: item)
            panel.reloadData()
        } else {
            sourceTable = table
            table.window?.makeFirstResponder(table)
            show(file, item: item)
        }
    }

    static func anchor(for table: NSTableView) -> NSRect {
        let visible = table.visibleRect
        let row = table.selectedRow
        guard row >= 0, row < table.numberOfRows else { return .zero }
        let rect = table.rect(ofRow: row).intersection(visible)
        return rect.isEmpty ? .zero : rect
    }

    func prepareShare(_ file: URL, item: SFTPDragItem, model: SFTPBrowserModel) -> NSSharingServicePicker {
        discardShare()
        let picker = NSSharingServicePicker(items: [file])
        pendingShare = .init(file: file, copy: model.dragCopy(for: file), delivered: item.delivered)
        self.picker = picker
        picker.delegate = self
        return picker
    }

    func sharingServicePicker(_ sender: NSSharingServicePicker, didChoose service: NSSharingService?) {
        guard sender === picker, chosenService == nil else { return }
        guard let service else { discardShare(); return }
        // AppKit can ask for the service delegate after notifying us of
        // the choice. Without that request, keep the browser's fallback.
        chosenService = ObjectIdentifier(service)
    }

    func sharingServicePicker(
        _ sender: NSSharingServicePicker, delegateFor service: NSSharingService
    ) -> (any NSSharingServiceDelegate)? {
        guard sender === picker, let share = pendingShare,
            chosenService == nil || chosenService == ObjectIdentifier(service) else { return nil }
        resetPicker()
        return SFTPShareDelegate.tracking(share, for: service)
    }

    private func discardShare() {
        if chosenService == nil { pendingShare?.finish() }
        resetPicker()
    }

    private func resetPicker() {
        pendingShare = nil
        chosenService = nil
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

/// AppKit's delegate is weak. Tie it to the service so closing the
/// browser cannot interrupt a read. A reused service can have several
/// exports of the same filename, each with its own staging URL.
@MainActor
private final class SFTPShareDelegate: NSObject, NSSharingServiceDelegate {
    struct Share {
        let file: URL
        // Keep the pinned directory alive even after the model releases it.
        let copy: SFTPBrowserModel.DragCopy?
        let delivered: @Sendable (URL) async -> Void

        func finish() {
            Task { [delivered, file] in await delivered(file) }
        }
    }

    private static let key = NSObject()
    private var shares: [URL: Share] = [:]

    static func tracking(_ share: Share, for service: NSSharingService) -> SFTPShareDelegate {
        let key = Unmanaged.passUnretained(Self.key).toOpaque()
        let delegate = objc_getAssociatedObject(service, key) as? SFTPShareDelegate ?? SFTPShareDelegate()
        objc_setAssociatedObject(service, key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        delegate.shares[share.file] = share
        return delegate
    }

    func sharingService(_ service: NSSharingService, didShareItems items: [Any]) {
        finish(items)
    }

    func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        finish(items)
    }

    private func finish(_ items: [Any]) {
        for case let file as URL in items {
            shares.removeValue(forKey: file)?.finish()
        }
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
                try await item.deliver { source in
                    do {
                        try Self.copyWithoutReplacing(source, to: url)
                        completion.reply(nil)
                    } catch { completion.reply(error) }
                }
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
