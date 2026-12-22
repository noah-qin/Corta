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
import Synchronization

/// The editor's flat list. Adopting a suggestion is an explicit value, not
/// a reference to the shell's changing working directory. Leaving the form
/// never changes a live pane, even when the saved kind differs from it.
@MainActor
@Observable
final class WorkspaceReview {
    enum Mode { case save, update, saveAs }
    enum Problem: Error, Equatable { case sourceChanged, missingChoice, unavailable, invalidName }

    struct Place: Equatable {
        let tabID: UUID
        let index: Int
        let title: String
        let ordinal: Int
        let frame: CGRect

        var label: String { title + " › " + L10n.format("workspace.pane", ordinal + 1) }

        func moved(from old: Place) -> Bool {
            tabID != old.tabID || index != old.index || ordinal != old.ordinal
                || abs(frame.midX - old.frame.midX) > 0.01 || abs(frame.midY - old.frame.midY) > 0.01
                || abs(frame.width - old.frame.width) > 0.01 || abs(frame.height - old.frame.height) > 0.01
        }
    }

    struct Previous: Identifiable {
        let place: Place
        let pane: WorkspacePane
        var id: UUID { pane.id }
    }

    struct Row: Identifiable {
        let pane: WorkspaceCapture.Pane
        let place: Place
        let previous: Previous?
        let updating: Bool
        var id: UUID { pane.id }
        var saved: WorkspacePaneStart? { previous?.pane.start }
        var current: WorkspaceCapture.Proposal {
            if saved == nil, pane.imported || updating, pane.proposal.kind.isManual {
                var manual = pane.proposal
                manual.directory = nil
                manual.mapped = false
                return manual
            }
            return pane.proposal
        }
        // A shortcut is an explicit choice, never an implicit update or a
        // way to adopt an imported pane or a one-time fallback.
        var suggestedPath: String? {
            guard updating, saved == nil, choice == nil, pane.priorID == nil, !pane.imported,
                !pane.localOverride, pane.pending == nil else { return nil }
            return current.plainLocalDirectory
        }
        private(set) var canUseCurrent = false
        var sameAsSavedDirectory: Bool?
        var choice: WorkspacePaneStart?
        var keepOffline = false
        var unavailable: String?
        var moved: Bool { previous.map { place.moved(from: $0.place) } ?? false }
        var typeChanged: Bool { saved.map { $0.kind != current.kind } ?? false }
        var directoryChanged: Bool {
            guard let saved, saved.kind == .local, current.kind == .local else { return false }
            guard let currentDirectory = current.directory, let savedDirectory = saved.directory else {
                return current.directory != saved.directory
            }
            if currentDirectory == savedDirectory { return false }
            return !(sameAsSavedDirectory ?? false)
        }
        var focusedDifferently: Bool { previous.map { $0.pane.isFocused != pane.focused } ?? false }
        var needsConfirmation: Bool { choice == nil || (unavailable != nil && !keepOffline) }
        // Keep decisions and every changed pane on screen. A kept saved
        // start is still a change when the folder, place or focus moved.
        var showInSummary: Bool {
            !updating || needsConfirmation || saved == nil || choice != saved || keepOffline
                || typeChanged || directoryChanged || moved || focusedDifferently
                || pane.imported || pane.localOverride
        }

        var unchanged: Bool {
            saved != nil && !moved && !typeChanged && !directoryChanged && !focusedDifferently
                && !needsConfirmation && choice == saved && !keepOffline
        }

        /// A known pending path can be explicitly kept on a first save.
        /// An arbitrary new path never gains an offline exception.
        var retainable: WorkspacePaneStart? { saved ?? pane.pending }

        mutating func select(_ value: WorkspacePaneStart, offline: Bool = false) {
            canUseCurrent = false
            choice = value
            keepOffline = offline && value == retainable && value.directory != nil
            unavailable = nil
        }

        mutating func check(_ available: Set<String>) {
            canUseCurrent = suggestedPath.map(available.contains) ?? false
            guard let path = choice?.directory else { return }
            if available.contains(path) {
                unavailable = nil
                keepOffline = false
            } else {
                unavailable = path
            }
        }
    }

    let mode: Mode
    let capture: WorkspaceCapture
    let original: Workspace?
    let originalDiagrams: [(title: String, shape: WorkspaceShape, focus: Int)]
    let library: WorkspaceStore.Snapshot
    let recordID: UUID
    let removed: [Previous]
    let removedTabs: [WorkspaceTab]
    let coordinator: WorkspaceCoordinator
    weak var source: TerminalWindowController?
    var name: String
    var rows: [Row]
    var showingLayout = false
    var checkGeneration = 0
    var isChecking = true
    var isSaving = false
    var errorMessage: String?
    nonisolated final class Flag: Sendable {
        private let state = Atomic(false)
        func set(_ value: Bool) { state.store(value, ordering: .relaxed) }
        var isSet: Bool { state.load(ordering: .relaxed) }
    }

    var obsolete = false {
        didSet { obsoleteFlag.set(obsolete) }
    }
    @ObservationIgnored nonisolated let obsoleteFlag = Flag()
    @ObservationIgnored var directoryCheckTask: Task<Void, Never>?

    init?(_ source: TerminalWindowController, mode: Mode, coordinator: WorkspaceCoordinator) {
        let snapshot = coordinator.snapshot
        let prior = source.workspaceID.flatMap { snapshot[$0] }
        guard snapshot.isWritable, (mode == .save) == (source.workspaceID == nil),
            mode == .save || prior != nil else { return nil }
        let editing = mode == .update ? prior : nil
        guard let capture = WorkspaceCapture(source, updating: editing) else { return nil }
        self.source = source
        self.coordinator = coordinator
        self.mode = mode
        self.library = snapshot
        self.capture = capture
        self.original = prior
        self.originalDiagrams = (prior?.tabs ?? []).enumerated().map { index, tab in
            (tab.displayName(index: index), WorkspaceShape(tab.layout),
             tab.layout.panes.firstIndex(where: \.isFocused) ?? 0)
        }
        self.recordID = editing?.id ?? UUID()
        let previous = Self.previousRows(editing)
        let list = Self.makeRows(capture, previous: previous, editing: editing != nil)
        self.rows = list
        let present = Set(list.map(\.id))
        self.removed = previous.filter { !present.contains($0.id) }
        let tabIDs = Set(capture.tabs.map(\.id))
        self.removedTabs = editing?.tabs.filter { !tabIDs.contains($0.id) } ?? []
        self.name = editing?.name ?? Self.defaultName(in: snapshot, capture: capture)
    }

    var normalizedName: String { Workspace.normalizedName(name) }

    var nameProblem: String? {
        guard !normalizedName.isEmpty, Workspace.isPlainText(normalizedName), normalizedName.utf8.count <= 512
        else { return L10n.text("workspace.invalidName") }
        return library.nameAvailable(normalizedName, except: recordID) ? nil : L10n.text("workspace.duplicateName")
    }

    var remaining: Int { rows.filter(\.needsConfirmation).count }
    var canSave: Bool {
        !obsolete && !isSaving && !isChecking && nameProblem == nil && remaining == 0
    }

    private static func defaultName(in library: WorkspaceStore.Snapshot, capture: WorkspaceCapture) -> String {
        let selected = capture.tabs[capture.selected]
        let local = selected.panes.first { $0.focused && $0.proposal.kind == .local }?.proposal.directory
            ?? capture.tabs.flatMap(\.panes).first { $0.proposal.kind == .local }?.proposal.directory
        let leaf = local.map { ($0 as NSString).lastPathComponent } ?? ""
        let trimmed = Workspace.normalizedName(leaf)
        let base = trimmed.isEmpty || trimmed == "/" ? L10n.text("workspace.defaultName") : trimmed
        if library.nameAvailable(base) { return base }
        var suffix = 2
        while !library.nameAvailable("\(base) \(suffix)") { suffix += 1 }
        return "\(base) \(suffix)"
    }

    private static func previousRows(_ record: Workspace?) -> [Previous] {
        guard let record else { return [] }
        return record.tabs.enumerated().flatMap { index, tab in
            let frames = WorkspaceShape(tab.layout).frames(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return tab.layout.panes.enumerated().map { offset, pane in
                let place = Place(tabID: tab.id, index: index, title: tab.displayName(index: index),
                                  ordinal: offset, frame: frames[offset])
                return Previous(place: place, pane: pane)
            }
        }
    }

    private static func makeRows(
        _ capture: WorkspaceCapture, previous: [Previous], editing: Bool
    ) -> [Row] {
        let saved = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        return capture.tabs.enumerated().flatMap { index, tab in
            let title = tab.customTitle ?? L10n.format("workspace.tab", index + 1)
            let frames = tab.shape.frames(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return tab.panes.enumerated().map { offset, pane in
                let old = saved[pane.id]
                let place = Place(tabID: tab.id, index: index, title: title, ordinal: offset, frame: frames[offset])
                var row = Row(pane: pane, place: place, previous: old, updating: editing)
                if let start = old?.pane.start {
                    if start.kind == row.current.kind || (pane.localOverride && row.current.kind == .local) {
                        row.choice = start
                    }
                } else if !editing && !pane.imported {
                    row.choice = pane.proposal.start
                }
                return row
            }
        }
    }

    /// Build only from the frozen topology and the reviewed choices.
    func record() throws -> Workspace {
        guard nameProblem == nil else { throw Problem.invalidName }
        var offset = 0
        let tabs = try capture.tabs.map { tab in
            let layout = try tab.shape.resolve {
                let row = rows[offset]
                guard !row.needsConfirmation, let start = row.choice else { throw Problem.missingChoice }
                offset += 1
                return WorkspacePane(id: row.id, isFocused: row.pane.focused, start: start)
            }
            return WorkspaceTab(id: tab.id, customTitle: tab.customTitle, layout: layout)
        }
        return try Workspace(id: recordID, name: normalizedName, size: capture.size,
                             tabs: tabs, selectedTabIndex: capture.selected).checked()
    }
}
