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
import Quartz

final class SFTPTableView: NSTableView {
    weak var owner: SFTPListingTable.Coordinator?
    private let prompt = NSTextField(labelWithString: "")

    func configureColumns(details: Bool) {
        for column in tableColumns { removeTableColumn(column) }
        let keys = details ? ["name", "kind", "size", "permissions", "modified"] : ["name", "size", "modified"]
        for key in keys {
            let column = NSTableColumn(identifier: .init(key))
            column.title = L10n.text("sftp.column." + key)
            column.minWidth = key == "name" ? 110 : 60
            column.width = ["name": 260, "modified": 170, "permissions": 100][key] ?? 80
            if ["name", "modified", "size"].contains(key) {
                column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            }
            addTableColumn(column)
        }
        if sortDescriptors.isEmpty { sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)] }
    }

    func showDrop(_ message: String?) {
        guard let message else { prompt.removeFromSuperview(); return }
        prompt.stringValue = message
        prompt.backgroundColor = .selectedContentBackgroundColor
        prompt.textColor = .alternateSelectedControlTextColor
        prompt.drawsBackground = true
        prompt.alignment = .center
        prompt.lineBreakMode = .byTruncatingMiddle
        guard let scroll = enclosingScrollView else { return }
        let area = scroll.contentView.frame
        let width = min(max(0, area.width - 12), prompt.intrinsicContentSize.width + 24)
        prompt.frame = NSRect(x: area.midX - width / 2, y: scroll.isFlipped ? area.minY + 8 : area.maxY - 32,
                              width: width, height: 24)
        if prompt.superview !== scroll { scroll.addSubview(prompt) }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        showDrop(nil)
        super.draggingEnded(sender)
    }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { owner?.preview.numberOfPreviewItems(in: nil) == 1 }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { if let panel { owner?.preview.begin(panel) } }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { if let panel { owner?.preview.end(panel) } }
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        showDrop(nil)
        super.draggingExited(sender)
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, let owner else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 36, 76: owner.open()
        case 49: present(share: false)
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenu(forRow: row(at: convert(event.locationInWindow, from: nil)))
    }

    func contextMenu(forRow row: Int) -> NSMenu? {
        guard isEnabled, let owner else { return nil }
        if row < 0 {
            deselectAll(nil)
        } else if !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ key: String, enabled: Bool = true) {
            let item = menu.addItem(withTitle: L10n.text("sftp.action." + key),
                                    action: #selector(performMenu(_:)), keyEquivalent: "")
            item.representedObject = key
            item.target = self
            item.isEnabled = enabled
        }
        if selectedRowIndexes.isEmpty {
            add("newDirectory")
            add("upload")
            add("refresh")
        } else {
            if owner.single?.kind == .directory { add("open") }
            add("download", enabled: owner.model.canDownloadSelection)
            add("edit", enabled: owner.model.canEditSelection)
            add("preview", enabled: owner.single?.kind == .file)
            add("share", enabled: owner.single?.kind == .file)
            add("rename", enabled: owner.single != nil)
            menu.addItem(.separator())
            add("delete", enabled: owner.model.canDeleteSelection)
        }
        return menu
    }

    @objc private func performMenu(_ item: NSMenuItem) {
        guard let owner, let key = item.representedObject as? String else { return }
        let model = owner.model
        switch key {
        case "newDirectory": model.requestNewDirectory()
        case "upload": model.requestUpload()
        case "refresh": model.refresh()
        case "open": owner.open()
        case "download": model.requestDownload()
        case "edit": model.requestEdit()
        case "preview", "share": present(share: key == "share")
        case "rename": if let entry = owner.single { model.requestRename(entry) }
        case "delete": model.requestDelete(model.visibleEntries(for: model.selection))
        default: break
        }
    }

    private func present(share: Bool) {
        guard let owner, let entry = owner.single, entry.kind == .file else { return }
        owner.preview.present(entry, model: owner.model, table: self, share: share)
    }
}
