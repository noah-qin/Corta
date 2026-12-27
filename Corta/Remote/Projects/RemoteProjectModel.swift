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

import Foundation
import Observation
import Synchronization

/// Drafts are local to the panel. No suggestion or layout event can start
/// a connection, save the draft, or affect the workspace's start policy.
@MainActor @Observable
final class RemoteProjectModel {
    struct Draft: Equatable {
        var fields = SSHTargetFields()
        var directory = ""
        var alias: String?

        init(_ project: RemoteProject? = nil) {
            guard let project else { return }
            fields = SSHTargetFields(project.target)
            directory = project.directory
            alias = project.usesAlias ? fields.host : nil
        }

        // Canonically equivalent Unicode paths can name distinct remote folders.
        func matches(_ other: Draft) -> Bool {
            self == other && directory.utf8.elementsEqual(other.directory.utf8)
        }

        var validationMessage: String? {
            if let problem = fields.inputProblem { return RemoteConnectForm.message(problem) }
            return RemoteProject.validPath(directory) ? nil : L10n.text("project.invalidDirectory")
        }

        func checked(for id: UUID, aliases: [String]) throws -> RemoteProject {
            let target = try fields.target.get()
            // A typed Host name that is currently an SSH alias is still an
            // alias: OpenSSH will resolve it through the config, and a later
            // rename must not fall through as a bare hostname.
            let usesAlias = alias == target.host || aliases.contains(target.host)
            return try RemoteProject(workspaceID: id, target: target, directory: directory,
                                     usesAlias: usesAlias).checked()
        }
    }

    enum Activity { case loading, saving, reviewing, connecting }
    enum Operation { case ssh, sftp, remove }

    struct Choice: Identifiable {
        let id: UUID
        let title: String
    }

    struct Proposal {
        let operation: Operation
        let project: RemoteProject
        let id = UUID()
    }

    let coordinator: WorkspaceCoordinator
    let store: RemoteProjectStore
    var loadAliases: () async -> [String] = { await SSHConfigHosts.loadSuggestions().hosts }
    var inspect: (RemoteProject) async -> [RemoteProjectCopy]? = RemoteEditStore.reviewLocalCopies
    var open: ((Operation, RemoteProject) -> Void)?

    private(set) var layouts: WorkspaceStore.Snapshot
    private(set) var snapshot: RemoteProjectStore.Snapshot?
    private(set) var selection: UUID?
    private(set) var pending: Proposal?
    private var baseline = Draft()
    private var isFirstLoad = true
    private(set) var aliases: [String] = []
    private(set) var activity: Activity?
    private(set) var message: String?
    var editingTarget = false
    var showingCopies = false
    private(set) var copies: [RemoteProjectCopy]?
    private(set) var isError = false
    private(set) var copyCheckFailed = false
    private(set) var unavailableTypedAlias: String?
    @ObservationIgnored private var revision: UInt64 = 0 {
        didSet { revisionMirror.set(revision) }
    }
    @ObservationIgnored private nonisolated let revisionMirror = RevisionMirror()
    @ObservationIgnored private var task: Task<Void, Never>?

    private nonisolated final class RevisionMirror: Sendable {
        private let value = Mutex<UInt64>(0)
        func set(_ revision: UInt64) { value.withLock { $0 = revision } }
        func matches(_ expected: UInt64) -> Bool { value.withLock { $0 == expected } }
    }

    private var contents = Draft()
    var draft: Draft {
        get { contents }
        set {
            // Losing focus can commit the same field value while a sheet
            // opens or a save disables the form. Only edits invalidate it.
            guard !newValue.matches(contents) else { return }
            if newValue.fields.host != contents.fields.host || newValue.alias != contents.alias {
                unavailableTypedAlias = nil
            }
            install(newValue)
        }
    }

    /// A selection change resets the review even when the two destinations match.
    private func install(_ value: Draft) {
        contents = value
        invalidate()
        copies = nil
        showingCopies = false
        message = nil
        isError = false
        copyCheckFailed = false
    }

    init(coordinator: WorkspaceCoordinator, store: RemoteProjectStore = .init()) {
        self.coordinator = coordinator
        self.store = store
        layouts = coordinator.snapshot
    }

    var selected: Workspace? { selection.flatMap { layouts[$0] } }
    var saved: RemoteProject? { selection.flatMap { snapshot?[$0] } }
    var canEdit: Bool { selected != nil && layouts.isWritable && snapshot != nil }
    var hasChanges: Bool { !draft.matches(baseline) }
    var missingAlias: Bool {
        if let alias = draft.alias, !aliases.contains(alias) { return true }
        if let typed = unavailableTypedAlias,
            typed == SSHTarget.named(draft.fields.host)?.host,
            !aliases.contains(typed) {
            return true
        }
        return false
    }

    var choices: [Choice] {
        var rows = layouts.records.map { Choice(id: $0.id, title: $0.name) }
        for project in snapshot?.projects ?? [] where layouts[project.id] == nil {
            rows.append(Choice(id: project.id, title: L10n.format(
                "project.orphan", project.target.displayName, String(project.id.uuidString.prefix(8)))))
        }
        return rows
    }

    func load(prefer id: UUID? = nil, editing project: RemoteProject? = nil) {
        guard pending == nil, activity == nil || activity == .loading else { return }
        let requested = id ?? project?.id
        guard requested == nil || !hasChanges else { return }
        let request = begin(.loading)
        task = Task { [store] in
            let result = await Task.detached(priority: .userInitiated) { try? store.load() }.value
            guard valid(request) else { return }
            let hosts = await loadAliases()
            guard valid(request) else { return }
            activity = nil
            layouts = coordinator.snapshot
            if hasChanges {
                // Keep the reviewed store revision too. A concurrent save in
                // another panel must still trip the store's stale-write check.
                refreshAliases(hosts)
                if result != snapshot { report("project.stale") }
                return
            }
            let initial = isFirstLoad
            isFirstLoad = false
            snapshot = result
            aliases = hosts
            if let requested {
                restoreRequest(requested, editing: project)
            } else {
                restore(selection ?? (initial ? choices.first?.id : nil))
            }
            if result == nil { report("project.unavailable") }
        }
    }

    private func refreshAliases(_ hosts: [String]) {
        if let host = SSHTarget.named(draft.fields.host)?.host, aliases.contains(host), !hosts.contains(host) {
            unavailableTypedAlias = host
        }
        aliases = hosts
        if missingAlias { report("project.aliasUnavailable") }
    }

    func layoutsChanged() {
        guard layouts != coordinator.snapshot else { return }
        layouts = coordinator.snapshot
        guard activity != .loading else { return }
        invalidate()
        if selected == nil, saved == nil, !hasChanges {
            restore(nil)
        }
    }

    /// External requests cannot pick a detached link. Only the panel's
    /// explicit picker can select one for removal.
    func reopen(_ id: UUID?, editing project: RemoteProject? = nil) {
        guard let target = id ?? project?.id, activity == nil, pending == nil, !hasChanges else { return }
        if selection == target, project == nil, let selected, selected == coordinator.snapshot[target] { return }
        restoreRequest(target, editing: project)
    }

    private func restoreRequest(_ target: UUID, editing project: RemoteProject?) {
        guard let layout = layouts[target], layout == coordinator.snapshot[target],
              project == nil || project?.id == target else {
            restore(nil)
            return
        }
        restore(target, editing: project)
    }

    func select(_ id: UUID?, editing project: RemoteProject? = nil) {
        guard !hasChanges, pending == nil, activity != .saving else { return }
        restore(id, editing: project)
    }

    func cancelEditing() {
        guard pending == nil, activity != .saving else { return }
        restore(selection)
    }

    private func restore(_ id: UUID?, editing project: RemoteProject? = nil) {
        selection = id.flatMap { layouts[$0] != nil || snapshot?[$0] != nil ? $0 : nil }
        let incoming = project?.id == selected?.id && canEdit ? project : nil
        editingTarget = canEdit && (incoming != nil || saved == nil)
        baseline = destination(saved)
        install(incoming.map { destination($0) } ?? baseline)
        unavailableTypedAlias = nil
        if missingAlias { report("project.aliasUnavailable") }
    }

    private func destination(_ project: RemoteProject?) -> Draft {
        var value = Draft(project)
        if aliases.contains(value.fields.host) { value.alias = value.fields.host }
        return value
    }

    func pick(_ alias: String) {
        guard aliases.contains(alias) else { return }
        draft.fields = SSHTargetFields(host: alias)
        draft.alias = alias
    }

    func invalidate() {
        pending = nil
        revision &+= 1
        task?.cancel()
        task = nil
        activity = nil
    }

    private func begin(_ action: Activity) -> UInt64 {
        invalidate()
        activity = action
        message = nil
        isError = false
        copyCheckFailed = false
        return revision
    }

    private func valid(_ request: UInt64) -> Bool {
        revision == request && !Task.isCancelled
    }

    private func report(_ key: String, error: Bool = true) {
        isError = error
        message = L10n.text(key)
    }

    private func problem(_ error: Error) {
        switch error {
        case let value as SSHTarget.Problem:
            isError = true
            message = RemoteConnectForm.message(value)
        case RemoteProject.Problem.directory: report("project.invalidDirectory")
        case RemoteProject.Problem.aliasUnavailable: report("project.aliasUnavailable")
        case RemoteProject.Problem.target: report("ui.connect.problem.host")
        case RemoteProject.Problem.limit: report("project.limit")
        case RemoteProject.Problem.stale: report("project.stale")
        default: report("project.unavailable")
        }
    }

    private func current() -> RemoteProject? {
        guard canEdit, let selection, selected == coordinator.snapshot[selection] else {
            report("project.stale")
            return nil
        }
        guard !missingAlias else {
            report("project.aliasUnavailable")
            return nil
        }
        do { return try draft.checked(for: selection, aliases: aliases) } catch { problem(error); return nil }
    }

}

extension RemoteProjectModel {
    func review() {
        guard pending == nil, activity == nil, let project = current() else { return }
        let request = begin(.reviewing)
        copies = nil
        showingCopies = false
        task = Task {
            let rows = await inspect(project)
            guard valid(request) else { return }
            activity = nil
            guard selected == coordinator.snapshot[project.id] else { report("project.stale"); return }
            copies = rows
            showingCopies = rows?.isEmpty == false
            if rows == nil {
                copyCheckFailed = true
                report("project.unknown")
            }
        }
    }

    func save() {
        guard pending == nil, activity == nil, let project = current() else { return }
        update(project, removing: false)
    }

    func propose(_ operation: Operation) -> Proposal? {
        guard pending == nil, activity == nil, let selection, selected == coordinator.snapshot[selection],
              operation != .remove || !hasChanges,
              let project = operation == .remove ? saved : current() else { return nil }
        let proposal = Proposal(operation: operation, project: project)
        pending = proposal
        return proposal
    }

    func cancel(_ proposal: Proposal) {
        if pending?.id == proposal.id { pending = nil }
    }

    /// Call only from the explicit approval button. A stale sheet, an
    /// edited draft or a disappeared alias cannot authorize another host.
    func approve(_ proposal: Proposal) {
        guard activity == nil, pending?.id == proposal.id else { return }
        pending = nil
        guard selection == proposal.project.id, selected == coordinator.snapshot[proposal.project.id] else { return }
        let project = proposal.project
        if proposal.operation == .remove {
            guard saved == project else { return }
            update(project, removing: true)
            return
        }
        guard current() == project else { return }
        connect(proposal)
    }

    private func connect(_ proposal: Proposal) {
        let request = begin(.connecting)
        task = Task { [store] in
            do {
                guard let ready = try await recheck(proposal.project, request: request) else { return }
                // Both privacy scopes share the link file. Writes already
                // check its revision, but opening a connection is read-only.
                let latest = try await Task.detached(priority: .userInitiated) { try store.load() }.value
                guard valid(request) else { return }
                guard latest == snapshot else { throw RemoteProject.Problem.stale }
                open?(proposal.operation, ready)
            } catch {
                if valid(request) { problem(error) }
            }
            if valid(request) { activity = nil }
        }
    }

    private func recheck(_ project: RemoteProject, request: UInt64) async throws -> RemoteProject? {
        let hosts = await loadAliases()
        guard valid(request) else { return nil }
        refreshAliases(hosts)
        // A name that became an alias since the sheet opened needs a
        // fresh decision too. Do not substitute it for the reviewed host.
        if !project.usesAlias, hosts.contains(project.target.host) { throw RemoteProject.Problem.stale }
        _ = try project.verified(aliases: hosts)
        guard canEdit, let selected, selected.id == project.id, coordinator.snapshot[project.id] == selected
        else { throw RemoteProject.Problem.stale }
        return project
    }

    private func update(_ project: RemoteProject, removing: Bool) {
        guard let before = snapshot else { return }
        let request = begin(.saving)
        task = Task { [store] in
            defer { if valid(request) { activity = nil } }
            do {
                var ready = project
                if !removing {
                    guard let checked = try await recheck(project, request: request) else { return }
                    ready = checked
                }
                guard valid(request) else { return }
                let pending = before.projects.filter { $0.id != ready.id } + (removing ? [] : [ready])
                let expectedSnapshot = coordinator.snapshot
                let snapshotMirror = coordinator.snapshotMirror
                let revisionMirror = self.revisionMirror
                let next: RemoteProjectStore.Snapshot = try await withCheckedThrowingContinuation { continuation in
                    RemoteProjectStore.writeQueue.async {
                        do {
                            let result = try store.replace(pending, reviewing: before, shouldCommit: {
                                revisionMirror.matches(request) && snapshotMirror.matches(expectedSnapshot)
                            })
                            continuation.resume(returning: result)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                guard valid(request) else { return }
                snapshot = next
                restore(selection)
                report(removing ? "project.removed" : "project.saved", error: false)
            } catch {
                if valid(request) { problem(error) }
            }
        }
    }
}
