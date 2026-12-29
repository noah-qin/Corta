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
import SwiftUI
import UniformTypeIdentifiers

/// The table owns selection and drop hit testing. The model still owns
/// paging, sorting and the transfer queue.
struct SFTPListingTable: NSViewRepresentable {
    typealias Entry = SFTPBrowserModel.Entry
    let model: SFTPBrowserModel
    let rows: [Entry]
    let details: Bool
    let path: String
    let page: Int
    let filter: String
    let selection: Set<String>
    let enabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = SFTPTableView()
        let owner = context.coordinator
        table.headerView = SFTPTableHeader(frame: NSRect(x: 0, y: 0, width: 1, height: 24))
        table.owner = owner
        table.delegate = owner
        table.dataSource = owner
        table.target = owner
        table.doubleAction = #selector(Coordinator.open)
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .inset
        table.rowHeight = 24
        table.registerForDraggedTypes(FileDropPolicy.registeredTypes)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        guard let table = view.documentView as? SFTPTableView else { return }
        let owner = context.coordinator
        owner.updating = true
        defer { owner.updating = false }
        let reset = !path.utf8.elementsEqual(owner.path.utf8) || page != owner.page || filter != owner.filter
        let columnsChanged = table.tableColumns.isEmpty || owner.details != details
        if columnsChanged { table.configureColumns(details: details) }
        let reload = reset || columnsChanged || owner.rows != rows
        owner.path = path
        owner.rows = rows
        owner.details = details
        owner.page = page
        owner.filter = filter
        table.isEnabled = enabled
        if reload { table.reloadData() }
        let selected = IndexSet(rows.indices.filter { selection.contains(rows[$0].id) })
        if table.selectedRowIndexes != selected { table.selectRowIndexes(selected, byExtendingSelection: false) }
        if reset, !rows.isEmpty { table.scrollRowToVisible(0) }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let model: SFTPBrowserModel
        var rows: [Entry] = []
        var path = ""
        var details = false
        var page = 0
        var filter = ""
        var updating = false
        let preview = SFTPQuickLook()

        init(_ model: SFTPBrowserModel) { self.model = model }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            let selected = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
            guard model.selection != selected else { return }
            model.selection = selected
            preview.selectionChanged(single, model: model, table: table)
        }

        @objc func open() {
            if let entry = single { model.navigateInto(entry) }
        }

        var single: Entry? {
            guard model.selection.count == 1 else { return nil }
            return model.visibleEntries(for: model.selection).first
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard !updating, let first = tableView.sortDescriptors.first else { return }
            switch first.key {
            case "size": model.sortColumn = .size
            case "modified": model.sortColumn = .modified
            default: model.sortColumn = .name
            }
            model.sortAscending = first.ascending
        }

        func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, rows.indices.contains(row) else { return nil }
            let id = column.identifier
            let cell = table.makeView(withIdentifier: id, owner: self) as? SFTPCell ?? SFTPCell(id: id)
            cell.configure(rows[row], column: id.rawValue)
            return cell
        }
    }
}

private final class SFTPCell: NSTableCellView {
    private static let icons = NSCache<NSString, NSImage>()
    private static var renewed = ContinuousClock.now
    private var displayedEntry: SFTPBrowserModel.Entry?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        Self.icons.removeAllObjects()
        if let displayedEntry { icon.image = Self.image(displayedEntry) }
    }
    private let text = NSTextField(labelWithString: "")
    private let icon = NSImageView()

    init(id: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = id
        text.lineBreakMode = .byTruncatingMiddle
        text.maximumNumberOfLines = 1
        textField = text
        addSubview(text)
        if id.rawValue == "name" {
            addSubview(icon)
            imageView = icon
            icon.imageScaling = .scaleProportionallyUpOrDown
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let start: CGFloat = imageView == nil ? 0 : 24
        icon.frame = NSRect(x: 0, y: bounds.midY - 9, width: 18, height: 18)
        text.frame = NSRect(x: start, y: bounds.midY - 9, width: max(0, bounds.width - start), height: 18)
    }

    func configure(_ entry: SFTPBrowserModel.Entry, column: String) {
        switch column {
        case "size":
            text.alignment = .right
            text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            text.stringValue = entry.kind == .directory ? "--"
                : entry.size.map(SFTPBrowserModel.formattedByteCount) ?? "--"
        case "kind": text.stringValue = entry.kind.title
        case "permissions":
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.stringValue = entry.permissions ?? "--"
        case "modified": text.stringValue = entry.modified.map(SFTPBrowserView.modified.string(from:)) ?? "--"
        default:
            text.stringValue = entry.displayName
            displayedEntry = entry
            icon.image = Self.image(entry)
        }
    }

    private static func image(_ entry: SFTPBrowserModel.Entry) -> NSImage? {
        guard entry.kind == .file || entry.kind == .directory else {
            return NSImage(systemSymbolName: entry.kind.symbolName, accessibilityDescription: nil)
        }
        let ext = (entry.name as NSString).pathExtension
        if ContinuousClock.now - renewed > .seconds(60) {
            icons.removeAllObjects()
            renewed = .now
        }
        let inferred = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        let fallback: UTType = entry.name.hasPrefix(".") && ext.isEmpty ? .plainText : .data
        let type: UTType = entry.kind == .directory ? .folder
            : inferred.flatMap { $0.isDynamic ? nil : $0 } ?? fallback
        let key = type.identifier as NSString
        if let icon = icons.object(forKey: key) { return icon }
        let icon = NSWorkspace.shared.icon(for: type)
        icons.countLimit = 128
        icons.setObject(icon, forKey: key)
        return icon
    }
}
