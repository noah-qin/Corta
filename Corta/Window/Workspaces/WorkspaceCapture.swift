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

/// A frozen review has no references to a title from the shell, the host
/// selected in Connect, a preset's name or a foreground command. The live
/// object identities serve only to detect a changed window before writing.
struct WorkspaceCapture {
    struct Proposal: Equatable {
        var kind: WorkspacePaneStart.Kind
        var directory: String?
        var mapped = false

        init(_ start: WorkspacePaneStart) {
            kind = start.kind
            directory = start.directory
            mapped = start.isMapped
        }

        init(local path: String?) {
            kind = .local
            directory = path.flatMap { WorkspacePaneStart.validPath($0) ? $0 : nil }
        }

        var start: WorkspacePaneStart? {
            if mapped, let directory { return .mapped(kind, directory) }
            return switch kind {
            case .chooseDirectory: .chooseDirectory
            case .local: directory.map(WorkspacePaneStart.localDirectory)
            case .remote: .manualRemote(fallbackDirectory: directory)
            case .preset: .manualPreset(fallbackDirectory: directory)
            }
        }

        /// Only a plain local start may use the one-click directory suggestion.
        var plainLocalDirectory: String? {
            guard case .localDirectory(let path) = start else { return nil }
            return path
        }
    }

    struct Pane: Identifiable {
        let id: UUID
        let live: ObjectIdentifier
        let session: ObjectIdentifier?
        let priorID: UUID?
        let imported: Bool
        let localOverride: Bool
        let pending: WorkspacePaneStart?
        let proposal: Proposal
        let focused: Bool

        func stillMatches(_ pane: TerminalPaneViewController, focused: Bool) -> Bool {
            !pane.didTeardown && ObjectIdentifier(pane) == live
                && pane.session.map(ObjectIdentifier.init) == session
                && pane.workspacePaneID == priorID && pane.isWorkspaceImport == imported
                && pane.pendingWorkspaceStart == pending && pane.workspaceLocalOverride == localOverride
                && self.focused == focused
        }
    }

    struct Tab: Identifiable {
        let id: UUID
        let live: ObjectIdentifier
        let priorID: UUID?
        let imported: Bool
        let customTitle: String?
        let shape: WorkspaceShape
        let panes: [Pane]

        func stillMatches(_ tab: TerminalTab) -> Bool {
            guard ObjectIdentifier(tab) == live, tab.workspaceTabID == priorID,
                tab.isWorkspaceImport == imported, tab.customTitle == customTitle,
                let currentShape = tab.split.workspaceShape, shape == currentShape
            else { return false }
            let current = tab.split.panesInLayoutOrder
            return panes.count == current.count && zip(panes, current).allSatisfy {
                $0.stillMatches($1, focused: $1 === tab.split.focusedPane)
            }
        }
    }

    let window: ObjectIdentifier
    let workspaceID: UUID?
    let size: Workspace.Size
    let tabs: [Tab]
    let selected: Int

    init?(_ source: TerminalWindowController, updating record: Workspace?) {
        guard let parent = source.window, let selected = source.tabs.firstIndex(where: { $0 === source.selectedTab }),
            source.tabs.count <= 64 else { return nil }
        window = ObjectIdentifier(parent)
        workspaceID = source.workspaceID
        let bounds = parent.contentView?.bounds ?? parent.frame
        size = Workspace.Size(width: bounds.width, height: bounds.height)
        self.selected = selected
        let savedTabs = Set(record?.tabs.map(\.id) ?? [])
        let savedPanes = Set(record?.panes.map(\.id) ?? [])
        let tabIDs = Dictionary(grouping: source.tabs.compactMap(\.workspaceTabID), by: { $0 })
        let paneIDs = Dictionary(grouping: source.tabs.flatMap { $0.split.panes.compactMap(\.workspacePaneID) },
                                 by: { $0 })
        var captured = [Tab]()
        var count = 0
        for tab in source.tabs {
            let split = tab.split
            guard let shape = split.workspaceShape else { return nil }
            let children = split.panesInLayoutOrder
            count += children.count
            guard count <= 128, shape.count == children.count,
                children.contains(where: { $0 === split.focusedPane }),
                !children.contains(where: \.didTeardown) else { return nil }
            // IDs, including IDs on leaves moved to another tab, are the
            // only correspondence. Repeated or imported claims get new IDs.
            let panes = children.map { pane in
                let known = pane.workspacePaneID.flatMap { id in
                    !pane.isWorkspaceImport && paneIDs[id]?.count == 1 && savedPanes.contains(id) ? id : nil
                }
                return Pane(
                    id: known ?? UUID(), live: ObjectIdentifier(pane), session: pane.session.map(ObjectIdentifier.init),
                    priorID: pane.workspacePaneID, imported: pane.isWorkspaceImport,
                    localOverride: pane.workspaceLocalOverride, pending: pane.pendingWorkspaceStart,
                    proposal: pane.workspaceProposal, focused: pane === split.focusedPane)
            }
            let known = tab.workspaceTabID.flatMap { id in
                !tab.isWorkspaceImport && tabIDs[id]?.count == 1 && savedTabs.contains(id) ? id : nil
            }
            captured.append(Tab(
                id: known ?? UUID(), live: ObjectIdentifier(tab), priorID: tab.workspaceTabID,
                imported: tab.isWorkspaceImport, customTitle: tab.customTitle, shape: shape, panes: panes))
        }
        tabs = captured
    }

    func stillMatches(_ source: TerminalWindowController) -> Bool {
        guard let current = source.window, current.isVisible, ObjectIdentifier(current) == window,
            source.workspaceID == workspaceID, source.tabs.count == tabs.count,
            source.tabs.firstIndex(where: { $0 === source.selectedTab }) == selected
        else { return false }
        let bounds = current.contentView?.bounds ?? current.frame
        guard size.width == bounds.width, size.height == bounds.height else { return false }
        return zip(tabs, source.tabs).allSatisfy { $0.stillMatches($1) }
    }

    /// Bind the live window to the IDs just written. Call this after
    /// `bind`, which clears the previous IDs on Save As. A partial stamp
    /// would leave the next update matching the wrong panes.
    @discardableResult
    func stamp(_ source: TerminalWindowController, record: Workspace) -> Bool {
        guard source.tabs.count == tabs.count else { return false }
        for (tab, live) in zip(tabs, source.tabs) {
            let children = live.split.panesInLayoutOrder
            guard tab.live == ObjectIdentifier(live),
                tab.panes.count == children.count,
                zip(tab.panes, children).allSatisfy({ $0.live == ObjectIdentifier($1) })
            else { return false }
        }
        let local = Set(record.panes.filter { $0.start.kind == .local }.map(\.id))
        for (tab, live) in zip(tabs, source.tabs) {
            live.workspaceTabID = tab.id
            live.isWorkspaceImport = false
            live.split.lastClosedPane?.workspacePaneID = nil
            for (pane, child) in zip(tab.panes, live.split.panesInLayoutOrder) {
                child.workspacePaneID = pane.id
                child.isWorkspaceImport = false
                if local.contains(pane.id) {
                    child.workspaceLocalOverride = false
                }
            }
        }
        return true
    }
}

extension TerminalPaneViewController {
    /// Connect uses a generated preset, a configured ssh command is still a
    /// preset. No host reports, executable arguments or remote paths cross
    /// the review boundary. The kernel verifies a shell's directory report.
    var workspaceProposal: WorkspaceCapture.Proposal {
        if let pendingWorkspaceStart { return .init(pendingWorkspaceStart) }
        if let preset {
            return .init(preset.connectTarget == nil
                         ? .manualPreset(fallbackDirectory: nil) : .manualRemote(fallbackDirectory: nil))
        }
        if restorableRemote != nil { return .init(.manualRemote(fallbackDirectory: nil)) }
        // A live shell must confirm its directory before it can be saved.
        let path: String?
        if let session {
            path = session.workingDirectory
                ?? launchDirectory.flatMap { session.pty.confirmedWorkingDirectory($0) }
        } else {
            path = launchDirectory
        }
        return .liveLocal(directory: path, guarded: workspaceMappedStart, bounded: true)
    }
}

extension WorkspaceCapture.Proposal {
    /// Keep a reviewed mapped start while the live shell is still in that
    /// directory. A later `cd`, or a one-time folder choice, becomes an
    /// ordinary local path.
    static func liveLocal(directory: String?, guarded: WorkspacePaneStart?, bounded: Bool = false) -> Self {
        if let guarded, guarded.isMapped, guarded.kind == .local, let mapped = guarded.directory,
            bounded ? sameDirectoryBounded(directory, mapped) : sameDirectory(directory, mapped)
        {
            return Self(guarded)
        }
        return Self(local: directory)
    }

    nonisolated static func sameDirectory(_ live: String?, _ mapped: String) -> Bool {
        guard let live else { return false }
        if live == mapped { return true }
        guard let resolvedLive = WorkspaceMapping.Folder.resolve(live),
            let resolvedMapped = WorkspaceMapping.Folder.resolve(mapped)
        else { return false }
        return resolvedLive == resolvedMapped
    }

    /// Bounded check for `@MainActor` capture so a stalled network volume
    /// cannot hang the UI indefinitely.
    static func sameDirectoryBounded(_ live: String?, _ mapped: String) -> Bool {
        guard let live else { return false }
        if live == mapped { return true }
        return PathProbe.answer(timeout: .milliseconds(200)) { sameDirectory(live, mapped) } ?? false
    }
}

/// Only geometry. A missing local choice has no implicit default, even in
/// the diagram. Build an encodable layout only after every row is resolved.
nonisolated indirect enum WorkspaceShape: Equatable {
    case leaf
    case split(Bool, Double, WorkspaceShape, WorkspaceShape)

    init(_ layout: PaneLayout) {
        switch layout {
        case .pane: self = .leaf
        case .split(let columns, let fraction, let first, let second):
            self = .split(columns, fraction, Self(first), Self(second))
        }
    }

    init(_ layout: WorkspaceLayout) {
        switch layout {
        case .pane: self = .leaf
        case .split(let columns, let fraction, let first, let second):
            self = .split(columns, fraction, Self(first), Self(second))
        }
    }

    var count: Int {
        switch self {
        case .leaf: 1
        case .split(_, _, let first, let second): first.count + second.count
        }
    }

    func resolve(_ next: () throws -> WorkspacePane) rethrows -> WorkspaceLayout {
        switch self {
        case .leaf: return .pane(try next())
        case .split(let columns, let fraction, let first, let second):
            return try .split(vertical: columns, position: fraction, first: first.resolve(next),
                              second: second.resolve(next))
        }
    }

    func frames(in box: CGRect) -> [CGRect] {
        switch self {
        case .leaf: return [box]
        case .split(let columns, let fraction, let first, let second):
            let (a, b) = box.divided(atDistance: (columns ? box.width : box.height) * fraction,
                                     from: columns ? .minXEdge : .minYEdge)
            return first.frames(in: a) + second.frames(in: b)
        }
    }
}
