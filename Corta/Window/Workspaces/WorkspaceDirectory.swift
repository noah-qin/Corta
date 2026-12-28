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
import Observation

/// A row is a snapshot of a particular action on a particular window or
/// saved layout. Selection survives reordering by ID, but an old click
/// cannot silently change from switching windows to starting new shells.
struct WorkspaceItem: Identifiable, Equatable {
    enum Action {
        case current, focus, closing, opening, open

        var title: String {
            switch self {
            case .current: L10n.text("workspace.currentWindow")
            case .focus: L10n.text("workspace.switchTo")
            case .closing: L10n.text("workspace.closing")
            case .opening: L10n.text("workspace.opening")
            case .open: L10n.text("workspace.open")
            }
        }

        var isLive: Bool { self == .current || self == .focus || self == .closing }
    }

    let record: Workspace
    let action: Action
    let owner: ObjectIdentifier?
    let subtitle: String
    let paths: [String]
    var id: UUID { record.id }

    func matches(_ query: String) -> Bool {
        let parts = query.split { $0.isWhitespace || $0 == "/" }
        return parts.allSatisfy { part in
            record.name.localizedStandardContains(part) || paths.contains { $0.localizedStandardContains(part) }
        }
    }
}

nonisolated extension Workspace {
    /// Prefer real local starts as the representative directory. Confirmed
    /// manual fallbacks also count and remain searchable in the list.
    var startPaths: [String] {
        let all = panes
        var seen = Set<String>()
        return [true, false].flatMap { local in
            all.compactMap { pane in
                guard (pane.start.kind == .local) == local, let path = pane.start.directory,
                    seen.insert(path).inserted else { return nil }
                return path
            }
        }
    }
}

nonisolated enum WorkspacePaths {
    /// Reversed components make shared suffixes adjacent. Identical paths
    /// are intentionally one entry: two layouts may use the same folder.
    static func subtitles(_ paths: [String]) -> [String: String] {
        let sorted = Set(paths).map { path in
            (path, path.split(separator: "/").reversed().map(String.init))
        }.sorted { $0.1.lexicographicallyPrecedes($1.1) }
        var results = [String: String]()
        for (index, pair) in sorted.enumerated() {
            let (path, components) = pair
            if components.isEmpty {
                results[path] = "/"
                continue
            }
            var count = 1
            for neighbour in [index - 1, index + 1] where sorted.indices.contains(neighbour) {
                let other = sorted[neighbour].1
                let common = zip(components, other).prefix { $0 == $1 }.count
                count = max(count, common + 1)
            }
            let suffix = components.prefix(count).reversed().joined(separator: " / ")
            results[path] = count > components.count ? "/ " + suffix : suffix
        }
        return results
    }

    static func abbreviated(_ path: String, home: String = NSHomeDirectory()) -> String {
        let normalizedHome = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        guard !normalizedHome.isEmpty, normalizedHome != "/" else { return path }
        if path == normalizedHome { return "~" }
        if path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }
}

extension WorkspaceCoordinator {
    func action(_ id: UUID, from source: TerminalWindowController?) -> WorkspaceItem.Action {
        if let controller = owner(id) {
            if controller.isConfirmingWorkspaceClose { return .closing }
            return controller === source ? .current : .focus
        }
        return isOpening(id) ? .opening : .open
    }

    func items(from source: TerminalWindowController?) -> [WorkspaceItem] {
        let records = snapshot.records
        let paths = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.startPaths) })
        let subtitles = WorkspacePaths.subtitles(paths.values.flatMap { $0 })
        let order = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($0.element, $0.offset) })
        let all = records.map { record in
            let directories = paths[record.id] ?? []
            let owner = owner(record.id)
            var subtitle: String
            if let firstPath = directories.first, let candidate = subtitles[firstPath] {
                if Workspace.nameKey(candidate) == Workspace.nameKey(record.name) {
                    let abbreviated = WorkspacePaths.abbreviated(firstPath)
                    subtitle = Workspace.nameKey(abbreviated) == Workspace.nameKey(record.name)
                        ? L10n.format("workspace.counts", record.tabs.count, record.panes.count)
                        : abbreviated
                } else {
                    subtitle = candidate
                }
            } else {
                subtitle = L10n.format("workspace.counts", record.tabs.count, record.panes.count)
            }
            if directories.count > 1 { subtitle += "  +\(directories.count - 1)" }
            return WorkspaceItem(record: record, action: action(record.id, from: source),
                                 owner: owner.map(ObjectIdentifier.init),
                                 subtitle: subtitle, paths: directories)
        }
        func rank(_ row: WorkspaceItem) -> Int {
            guard row.action.isLive else { return recent.count + 2 }
            if row.id == source?.workspaceID { return recent.count + 1 }
            return order[row.id] ?? recent.count
        }
        return all.sorted { lhs, rhs in
            let left = rank(lhs)
            let right = rank(rhs)
            if left != right { return left < right }
            return lhs.record.name.localizedStandardCompare(rhs.record.name) == .orderedAscending
        }
    }

    func accepts(_ row: WorkspaceItem, from source: TerminalWindowController?) -> Bool {
        snapshot[row.id] == row.record && action(row.id, from: source) == row.action
            && owner(row.id).map(ObjectIdentifier.init) == row.owner
    }

    @discardableResult
    func choose(_ row: WorkspaceItem, from source: TerminalWindowController?) -> Bool {
        guard accepts(row, from: source) else { return false }
        request(row.id)
        return true
    }
}

@MainActor
@Observable
final class WorkspaceSelection {
    private(set) var all = [WorkspaceItem]()
    private(set) var rows = [WorkspaceItem]()
    private(set) var query = ""
    private(set) var selected: UUID?
    var current: WorkspaceItem? { rows.first { $0.id == selected } }
    var unavailable = Set<UUID>()
    var inspecting: UUID?
    var footer: String?
    var readOnly = false

    var detail: WorkspaceItem? {
        guard let inspecting else { return nil }
        return all.first { $0.id == inspecting }
    }

    func reset(_ items: [WorkspaceItem]) {
        all = items
        inspecting = nil
        unavailable = []
        search("")
    }

    func refresh(_ items: [WorkspaceItem]) {
        all = items
        rows = items.filter { $0.matches(query) }
        if current == nil { selected = nil }
        if detail == nil { inspecting = nil }
    }

    func search(_ value: String) {
        query = value
        rows = all.filter { $0.matches(value) }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            selected = (rows.first { $0.action == .focus } ?? rows.first { $0.action == .current })?.id
        } else {
            selected = (rows.first { $0.record.name.caseInsensitiveCompare(trimmed) == .orderedSame } ?? rows.first)?.id
        }
    }

    func highlight(_ id: UUID) {
        if rows.contains(where: { $0.id == id }) { selected = id }
    }

    @discardableResult
    func move(_ step: Int) -> Bool {
        guard !rows.isEmpty else { return false }
        let previous = selected
        if let index = rows.firstIndex(where: { $0.id == selected }) {
            selected = rows[(index + step + rows.count) % rows.count].id
        } else {
            selected = step > 0 ? rows.first?.id : rows.last?.id
        }
        return selected != previous
    }
}
