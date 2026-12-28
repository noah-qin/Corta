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
import CortaPOSIX
import SwiftUI

/// Machine-local hints only. A resolved path must still pass the mapping
/// preview and confirmation before any saved start directory can change.
nonisolated extension WorkspaceStore {
    private var bookmarkFile: URL { directory.appendingPathComponent("workspace-folders.plist") }

    private func bookmarks() -> [String: Data] {
        guard let data = try? PrivateFile.readBounded(bookmarkFile, maximumBytes: 2_097_152),
            let values = try? PropertyListDecoder().decode([String: Data].self, from: data) else { return [:] }
        return values
    }

    // Resolving a path can block on a disconnected filesystem. Do not
    // keep the workspace lock or its serial save queue waiting for hints.
    static let bookmarkQueue = DispatchQueue(label: "Corta.WorkspaceBookmarks", qos: .utility)

    func scheduleBookmarks(for records: [Workspace], revision: Data) {
        Self.bookmarkQueue.async {
            let current = { (try? PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumBytes)) == revision }
            guard current() else { return }
            refreshBookmarks(for: records, current: current)
        }
    }

    private func refreshBookmarks(for records: [Workspace], current: () -> Bool) {
        let paths = Set(records.flatMap(\.panes).compactMap { pane in
            pane.start.kind == .local ? pane.start.directory : nil
        })
        if paths.isEmpty {
            guard current() else { return }
            try? PrivateFile.removeIfPresent(bookmarkFile)
            return
        }
        let previous = bookmarks()
        var entries: [String: Data] = [:]
        var budget = 1_900_000
        for path in paths.sorted().prefix(256) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isDirectoryKey])
            let data: Data?
            if values?.volumeIsLocal == true, values?.isDirectory == true {
                data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            } else {
                data = previous[path]
            }
            guard let data, data.count + path.utf8.count < budget else { continue }
            entries[path] = data
            budget -= data.count + path.utf8.count
        }
        guard entries != previous,
            let encoded = try? PropertyListEncoder().encode(entries) else { return }
        try? PrivateFile.replace(at: bookmarkFile, with: encoded, shouldCommit: current,
                                 prepare: { makeOwnerOnly(descriptor: $0) })
    }

    func movedFolder(for path: String) -> String? {
        guard let data = bookmarks()[path] else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              url.isFileURL, url.path != path, WorkspacePaneStart.validPath(url.path),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
              FileManager.default.isReadableFile(atPath: url.path),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        if stale {
            Self.bookmarkQueue.async {
                var entries = bookmarks()
                guard entries[path] == data,
                      let refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil,
                                                            relativeTo: nil) else { return }
                entries[path] = refreshed
                guard let encoded = try? PropertyListEncoder().encode(entries),
                    encoded.count <= 2_097_152 else { return }
                try? PrivateFile.replace(at: bookmarkFile, with: encoded, shouldCommit: { bookmarks()[path] == data },
                                         prepare: { makeOwnerOnly(descriptor: $0) })
            }
        }
        return url.path
    }
}

struct WorkspacePathControl: NSViewRepresentable {
    let path: String
    let select: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(select) }
    func makeNSView(context: Context) -> NSPathControl {
        let control = NSPathControl()
        control.pathStyle = .standard
        control.isEditable = false
        control.setAccessibilityLabel(L10n.text("workspace.fullPath"))
        control.target = context.coordinator
        control.action = #selector(Coordinator.choose(_:))
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return control
    }

    func updateNSView(_ view: NSPathControl, context: Context) {
        view.isEnabled = context.environment.isEnabled
        context.coordinator.select = select
        updateItems(in: view, coordinator: context.coordinator)
    }

    func updateItems(in view: NSPathControl, coordinator: Coordinator) {
        // Avoid having AppKit query filesystems while the user edits a path.
        var path = self.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard coordinator.path != path else { return }
        coordinator.path = path
        view.pathItems = (path as NSString).pathComponents.map { component in
            let item = NSPathControlItem()
            item.title = component
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            return item
        }
    }

    final class Coordinator: NSObject {
        var path = ""
        var select: (String) -> Void
        init(_ select: @escaping (String) -> Void) { self.select = select }
        @objc func choose(_ control: NSPathControl) {
            guard control.isEnabled, let index = control.pathItems.firstIndex(where: { $0 === control.clickedPathItem })
        else { return }
            let components = (path as NSString).pathComponents
            guard components.indices.contains(index) else { return }
            select(NSString.path(withComponents: Array(components[...index])))
        }
    }
}
