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
import Observation

@Observable
final class QuickJump {
    struct Item: Identifiable {
        enum Action {
            case focus(pane: UUID, session: UUID)
            case failure(RecentFailures.Target)
            case workspace(WorkspaceItem)
            case directory(String)
        }
        let title: String
        let detail: String
        let symbol: String
        let action: Action
        var branch: String?
        var root: String?
        var id: String {
            switch action {
            case .focus(let pane, let session): "pane-\(pane)-\(session)"
            case .failure(let target): "failed-\(target.source.pane)-\(target.failure.id)"
            case .workspace(let item): "workspace-\(item.id)"
            case .directory(let path): "directory-" + path
            }
        }
        var matchesWorktree: Bool { root != nil }
        var subtitle: String {
            [branch, detail.isEmpty ? nil : detail, root == detail ? nil : root]
                .compactMap { $0 }.joined(separator: " · ")
        }
        func matches(_ query: String) -> Bool {
            if query.isEmpty { return true }
            if case .workspace(let item) = action, item.matches(query) { return true }
            let keywords = title + " " + subtitle
            return query.split(whereSeparator: \.isWhitespace).allSatisfy {
                keywords.localizedStandardContains(String($0))
            }
        }
    }

    private(set) var rows: [Item] = []
    private(set) var selection: String?
    private(set) var notice: String?
    private var entries: [Item] = []
    private var paths: [String: String] = [:]
    private weak var source: TerminalWindowController?
    @ObservationIgnored private var indexing: Task<Void, Never>?
    var query = "" { didSet { notice = nil; filter() } }
    var onlyWorktrees = false { didSet { notice = nil; filter() } }

    init(entries: [Item] = []) {
        self.entries = entries
        filter()
    }

    func start(over controller: TerminalWindowController?, delegate: AppDelegate) {
        source = controller
        let panes = AgentDirectory.panes.filter { !$0.isPrivate && !$0.didTeardown && $0.isOperable }
        for pane in panes { add(pane) }
        let available = delegate.workspaces.items(from: controller)
        for item in available where item.action == .open {
            entries.append(Item(title: item.record.name, detail: item.subtitle, symbol: "rectangle.3.group",
                                action: .workspace(item)))
            if let path = item.paths.first { paths[entries[entries.count - 1].id] = path }
        }
        let active = Set(paths.values)
        addFailures(in: panes)
        if ConfigurationStore.shared.configuration.directoryHistory {
            for visit in DirectoryHistoryStore.shared.history.ranked() where !active.contains(visit.path) {
                guard Self.canShow(visit.path) else { continue }
                entries.append(Self.folder(visit.path))
            }
        }
        filter()
        // Only inspect directories the terminal kernel confirmed for live
        // panes. A path from history or an OSC report cannot trigger a read.
        let local = entries.compactMap { entry -> String? in
            guard case .focus = entry.action else { return nil }
            return paths[entry.id]
        }
        let task = Task.detached(priority: .utility) { GitWorktreeIndex(directories: local) }
        indexing = Task { [weak self] in
            let index = await withTaskCancellationHandler {
                await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled else { return }
            self?.apply(index)
        }
    }

    private static func canShow(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 4096 && SFTPBrowserModel.peerText(path, limit: 4096) == path
    }

    private static func folder(_ path: String) -> Item {
        Item(title: (path as NSString).lastPathComponent, detail: path, symbol: "folder", action: .directory(path))
    }

    private func add(_ pane: TerminalPaneViewController) {
        guard let session = pane.session, let tab = pane.splitController?.tab,
            let owner = tab.controller, !owner.isPrivate, !owner.busyForMerge else { return }
        let state = pane.remote.state
        let local = state == .local ? session.workingDirectory : nil
        let location = AgentDirectory.breadcrumb(for: pane, forFailure: true)
        let title = pane.windowTitle.displayedTitle
        let program = session.foregroundProcessName
        let details = [location, program, local, pane.remote.connectionHost, agentState(pane)].compactMap { $0 }
        let item = Item(title: title, detail: SFTPBrowserModel.peerText(details.joined(separator: " · ")),
                        symbol: "terminal", action: .focus(pane: pane.taskNotifier.paneID, session: session.id))
        entries.append(item)
        if let local, Self.canShow(local) { paths[item.id] = local }
    }

    private func agentState(_ pane: TerminalPaneViewController) -> String? {
        guard ConfigurationStore.shared.configuration.agentStatus, let status = pane.agents.status else { return nil }
        return [status.kind.map { L10n.text("agent.kind." + $0.rawValue) },
                L10n.text("agent.state." + status.state.rawValue),
                pane.agents.statusIsUnverified ? L10n.text("agent.unverified") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func addFailures(in panes: [TerminalPaneViewController]) {
        let live = Dictionary(panes.map { ($0.taskNotifier.paneID, $0) }, uniquingKeysWith: { first, _ in first })
        var history: [UUID: ArraySlice<CommandRecord>] = [:]
        for row in RecentFailures(panes: panes).rows {
            let id = row.id.source.pane
            guard let pane = live[id], pane.splitController?.tab?.controller?.isPrivate == false,
                  let session = pane.session else { continue }
            if history[id] == nil { history[id] = session.commandRecords.recordsInOrder.suffix(RecentCommands.limit) }
            let target = row.id.failure
            let command = history[id]?.last { $0.id == target.id && $0.endedAt == target.endedAt }
            // Never label a failed command with the pane's later working
            // directory. Historical paths are display-only, never probes.
            let path = command?.host == nil ? command?.workingDirectory.flatMap { Self.canShow($0) ? $0 : nil } : nil
            let context = [row.breadcrumb, row.time, path].compactMap { $0 }.joined(separator: " · ")
            let failure = Item(title: row.status, detail: context,
                               symbol: "exclamationmark.triangle", action: .failure(row.id))
            entries.append(failure)
            paths[failure.id] = path
        }
    }

    /// Prefer an existing pane or saved layout to opening a duplicate shell.
    func apply(_ index: GitWorktreeIndex) {
        var shown = Set<String>()
        let byRoot = Dictionary(index.checkouts.map { ($0.root, $0) }, uniquingKeysWith: { first, _ in first })
        for offset in entries.indices {
            let item = entries[offset]
            let path = paths[item.id] ?? {
                if case .directory(let path) = item.action { return path }
                return nil
            }()
            guard let path, let checkout = index.current[path] ?? byRoot[path]
            else { continue }
            if case .failure = item.action {
                // A failure can be revealed even after the shell changed
                // directories. Keep the folder as a separate destination.
            } else {
                shown.insert(checkout.root)
            }
            entries[offset].branch = checkout.branch
            entries[offset].root = checkout.root
        }
        for checkout in index.checkouts where shown.insert(checkout.root).inserted && Self.canShow(checkout.root) {
            var entry = Self.folder(checkout.root)
            entry.branch = checkout.branch
            entry.root = checkout.root
            entries.append(entry)
        }
        filter()
    }

    private func filter() {
        let old = selection
        rows = entries.filter { (!onlyWorktrees || $0.matchesWorktree) && $0.matches(query) }
        // A late worktree index must not arm another target after a failed activation.
        guard notice == nil else { return }
        if !rows.contains(where: { $0.id == old }) { selection = rows.first?.id }
    }

    func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        let position = rows.firstIndex { $0.id == selection } ?? (step > 0 ? -1 : rows.count)
        selection = rows[min(rows.count - 1, max(0, position + step))].id
        notice = nil
    }

    func stop() {
        indexing?.cancel()
        indexing = nil
    }

    func activate(
        _ id: String,
        delegate: AppDelegate,
        directoryExists: (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    ) -> Bool {
        activate(id) { row in
            switch row.action {
            case .focus(let paneID, let sessionID):
                guard let pane = AgentDirectory.pane(withID: paneID), !pane.didTeardown, pane.isOperable,
                      !pane.isPrivate, pane.session?.id == sessionID, let tab = pane.splitController?.tab,
                      let owner = tab.controller, !owner.busyForMerge, !owner.isPrivate else { return false }
                AgentDirectory.focus(pane)
                return true
            case .failure(let target):
                return RecentFailures.jump(to: target, in: AgentDirectory.panes) == .focused
            case .workspace(let item):
                guard delegate.workspaces.accepts(item, from: source) else { return false }
                return delegate.workspaces.choose(item, from: source)
            case .directory(let path):
                guard Self.canShow(path), directoryExists(path) else { return false }
                delegate.openFolders([URL(fileURLWithPath: path, isDirectory: true)])
                return true
            }
        }
    }

    /// Remove only the exact stale identity on failure, keeping the query
    /// and never falling back to a different entry with the same name.
    func activate(_ id: String, perform: (Item) -> Bool) -> Bool {
        guard let row = rows.first(where: { $0.id == id }) else {
            markUnavailable(id)
            return false
        }
        guard perform(row) else {
            markUnavailable(id)
            return false
        }
        notice = nil
        return true
    }

    private func markUnavailable(_ id: String) {
        entries.removeAll { $0.id == id }
        paths.removeValue(forKey: id)
        rows = entries.filter { (!onlyWorktrees || $0.matchesWorktree) && $0.matches(query) }
        selection = nil
        notice = L10n.text("jump.unavailable")
    }
}
