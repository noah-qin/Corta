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

/// Where a drop goes, from the row it is over; pure, for tests.
nonisolated enum SFTPDropDestination: Equatable {
    /// The folder shown.
    case current(path: String)
    /// A folder row: the folder's path and its name.
    case folder(path: String, name: String)

    static func resolve(
        row: Int?, entries: some RandomAccessCollection<SFTPBrowserModel.Entry>, currentPath: String
    ) -> Self {
        if let row, row >= 0, row < entries.count {
            let entry = entries[entries.index(entries.startIndex, offsetBy: row)]
            guard entry.kind == .directory else { return .current(path: currentPath) }
            return .folder(path: SFTPBrowserModel.joinPath(currentPath, entry.name), name: entry.displayName)
        }
        return .current(path: currentPath)
    }

    var path: String {
        switch self {
        case .current(let path), .folder(let path, _): path
        }
    }

    /// What the listing says while files are held over it.
    func prompt(count: Int) -> String {
        switch self {
        // The folder by name, as the path bar ends: a whole path ran out of
        // room before the part that says where.
        case .current(let path):
            // Sanitised as the folder row's name is: the server named it.
            L10n.format(
                "sftp.drop.current", count,
                path == "/" ? "/" : SFTPBrowserModel.displayName((path as NSString).lastPathComponent))
        case .folder(_, let name): L10n.format("sftp.drop.folder", name)
        }
    }
}

extension SFTPListingTable.Coordinator {
    func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard let destination = destination(info, row: row, operation: operation) else { return [] }
        if case .folder = destination {
            tableView.setDropRow(row, dropOperation: .on)
        } else {
            tableView.setDropRow(-1, dropOperation: .on)
        }
        let count = info.draggingPasteboard.pasteboardItems?.count ?? 1
        (tableView as? SFTPTableView)?.showDrop(destination.prompt(count: count))
        return .copy
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
        dropOperation operation: NSTableView.DropOperation
    ) -> Bool {
        defer { (tableView as? SFTPTableView)?.showDrop(nil) }
        guard let target = destination(info, row: row, operation: operation) else { return false }
        return model.receiveFileDrop(info.draggingPasteboard, into: target.path)
    }

    func destination(
        _ info: any NSDraggingInfo, row: Int, operation: NSTableView.DropOperation
    ) -> SFTPDropDestination? {
        guard model.connectionState == .connected, info.draggingSource == nil,
              model.appliedFilter == model.filterText, path.utf8.elementsEqual(model.currentPath.utf8),
              FileDropPolicy.accepts(types: info.draggingPasteboard.types ?? [], isLocal: false) else { return nil }
        return SFTPDropDestination.resolve(row: operation == .on ? row : nil, entries: rows, currentPath: path)
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard rows.indices.contains(row), path.utf8.elementsEqual(model.currentPath.utf8) else { return nil }
        guard rows[row].kind == .file else {
            if rows[row].kind == .directory { model.receptionError = L10n.text("sftp.drag.useDownload") }
            return nil
        }
        return SFTPFilePromise.provider(for: model.dragItem(for: rows[row]))
    }
}
