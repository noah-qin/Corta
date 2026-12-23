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

/// The editor's flat list. Adopting a suggestion is an explicit value, not
/// a reference to the shell's changing working directory. Leaving the form
/// never changes a live pane, even when the saved kind differs from it.
@MainActor
@Observable
final class WorkspaceReview {
    enum Mode { case save, saveAs }
    enum Problem: Error, Equatable { case sourceChanged, missingChoice, unavailable, invalidName }

    struct Place: Equatable {
        let tabID: UUID
        let index: Int
        let title: String
        let ordinal: Int
        let frame: CGRect

        var label: String { title + " › " + L10n.format("workspace.pane", ordinal + 1) }
    }

    struct Row: Identifiable {
        let pane: WorkspaceCapture.Pane
        let place: Place
        var id: UUID { pane.id }
        var current: WorkspaceCapture.Proposal {
            if pane.imported, pane.proposal.kind.isManual {
                var manual = pane.proposal
                manual.directory = nil
                manual.mapped = false
                return manual
            }
            return pane.proposal
        }
        var choice: WorkspacePaneStart?
        var keepOffline = false
        var unavailable: String?
        var needsConfirmation: Bool { choice == nil || (unavailable != nil && !keepOffline) }

        /// A known pending path can be explicitly kept on a first save.
        /// An arbitrary new path never gains an offline exception.
        var retainable: WorkspacePaneStart? { pane.pending }

        mutating func select(_ value: WorkspacePaneStart, offline: Bool = false) {
            choice = value
            keepOffline = offline && value == retainable && value.directory != nil
            unavailable = nil
        }

        mutating func check(_ available: Set<String>) {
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
    let library: WorkspaceStore.Snapshot
    let recordID: UUID
    let coordinator: WorkspaceCoordinator
    weak var source: TerminalWindowController?
    var name: String
    var rows: [Row]
    var checkGeneration = 0
    var isChecking = true
    var isSaving = false
    var errorMessage: String?
    var obsolete = false
    @ObservationIgnored var directoryCheckTask: Task<Void, Never>?

    init?(_ source: TerminalWindowController, mode: Mode, coordinator: WorkspaceCoordinator) {
        let snapshot = coordinator.snapshot
        let prior = source.workspaceID.flatMap { snapshot[$0] }
        guard snapshot.isWritable, (mode == .save) == (source.workspaceID == nil),
            mode == .save || prior != nil else { return nil }
        guard let capture = WorkspaceCapture(source, updating: nil) else { return nil }
        self.source = source
        self.coordinator = coordinator
        self.mode = mode
        self.library = snapshot
        self.capture = capture
        self.original = prior
        self.recordID = UUID()
        self.rows = Self.makeRows(capture)
        self.name = Self.defaultName(in: snapshot, capture: capture)
    }

    var normalizedName: String { Workspace.normalizedName(name) }

    var nameProblem: String? {
        guard !normalizedName.isEmpty, Workspace.isPlainText(normalizedName), normalizedName.utf8.count <= 512
        else { return L10n.text("workspace.invalidName") }
        return library.nameAvailable(normalizedName) ? nil : L10n.text("workspace.duplicateName")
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

    private static func makeRows(_ capture: WorkspaceCapture) -> [Row] {
        capture.tabs.enumerated().flatMap { index, tab in
            let title = tab.customTitle ?? L10n.format("workspace.tab", index + 1)
            let frames = tab.shape.frames(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return tab.panes.enumerated().map { offset, pane in
                let place = Place(tabID: tab.id, index: index, title: title, ordinal: offset, frame: frames[offset])
                var row = Row(pane: pane, place: place)
                if !pane.imported {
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
