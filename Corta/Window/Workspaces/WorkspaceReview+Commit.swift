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

extension WorkspaceReview {
    /// Use a budget of this form's own. The shared probe budget skips a
    /// path when other checks are outstanding, and a skipped path would
    /// look missing here. Work in small groups, still with one deadline.
    nonisolated static func verify(_ paths: Set<String>) -> Set<String> {
        let all = Array(paths)
        let deadline = DispatchTime.now() + .seconds(2)
        let budget = PathProbe.Budget(limit: 8)
        var result = Set<String>()
        for i in stride(from: 0, to: all.count, by: 8) {
            let now = DispatchTime.now()
            guard now < deadline, !Task.isCancelled else { break }
            let nanos = min(500_000_000, Int(deadline.uptimeNanoseconds - now.uptimeNanoseconds))
            result.formUnion(PathProbe.directories(
                among: all[i..<min(i + 8, all.count)], timeout: .nanoseconds(nanos),
                isDirectory: { PaneSpawn.directoryError($0) == 0 }, budget: budget))
        }
        return result
    }

    /// A switcher hint is only for a folder the probe actually answered.
    /// A timeout or a skipped check is not evidence that the folder is gone.
    struct StartProbe: Equatable, Sendable {
        var available: Set<String>
        var checked: Set<String>
    }

    nonisolated static func probe(_ paths: Set<String>) -> StartProbe {
        let deadline = DispatchTime.now() + .seconds(2)
        var available = Set<String>()
        var checked = Set<String>()
        for path in paths {
            let now = DispatchTime.now()
            guard now < deadline, !Task.isCancelled else { break }
            let nanos = min(500_000_000, Int(deadline.uptimeNanoseconds - now.uptimeNanoseconds))
            guard let exists = PathProbe.answer(
                timeout: .nanoseconds(nanos), { PaneSpawn.directoryError(path) == 0 })
            else { continue }
            checked.insert(path)
            if exists { available.insert(path) }
        }
        return StartProbe(available: available, checked: checked)
    }

    static func unavailableIDs(starts: [UUID: [String]], probe: StartProbe) -> Set<UUID> {
        Set(starts.compactMap { id, folders in
            folders.contains { probe.checked.contains($0) && !probe.available.contains($0) } ? id : nil
        })
    }

    func checkDirectories() async {
        guard !obsolete else { return }
        isChecking = true
        defer { isChecking = false }
        let paths = Set(rows.compactMap { $0.choice?.directory })
        let available = await Task.detached(priority: .userInitiated) { Self.verify(paths) }.value
        guard !obsolete, !Task.isCancelled else { return }
        for index in rows.indices { rows[index].check(available) }
    }

    private var isCurrent: Bool {
        guard !obsolete, let source, capture.stillMatches(source), coordinator.snapshot == library else {
            return false
        }
        if let original { return coordinator.owner(original.id) === source }
        return source.workspaceID == nil
    }

    /// A stale sheet may not re-create a removed workspace. The last check
    /// runs after writing the temporary file and before the atomic rename.
    @discardableResult
    func commit(to destination: WorkspaceStore? = nil) async throws -> Workspace {
        let store = destination ?? coordinator.store
        guard isCurrent else { throw Problem.sourceChanged }
        guard canSave else { throw Problem.missingChoice }
        let proposed = try record()
        isSaving = true
        defer { isSaving = false }
        errorMessage = nil
        let previous = library
        var records = previous.records
        if let index = records.firstIndex(where: { $0.id == proposed.id }) {
            records[index] = proposed
        } else {
            records.append(proposed)
        }
        let pending = records
        let paths = Set(rows.compactMap { $0.keepOffline ? nil : $0.choice?.directory })
        let available = await Task.detached(priority: .userInitiated) { Self.verify(paths) }.value
        guard paths == available else {
            for index in rows.indices where !rows[index].keepOffline { rows[index].check(available) }
            throw Problem.unavailable
        }
        guard isCurrent, !Task.isCancelled else { throw Problem.sourceChanged }
        let next = try await Task.detached(priority: .userInitiated) { [self] in
            try store.replace(pending, reviewing: previous, shouldCommit: {
                DispatchQueue.main.sync { self.isCurrent }
            })
        }.value
        coordinator.install(next)
        // Check the live window before bind: Save As clears pane IDs.
        guard let source, capture.stillMatches(source),
            coordinator.bind(proposed.id, to: source),
            capture.stamp(source, record: proposed)
        else { throw Problem.sourceChanged }
        source.refreshWorkspaceCards()
        (NSApp.delegate as? AppDelegate)?.noteLayoutChanged()
        return proposed
    }

    func explain(_ error: Error) {
        switch error {
        case Problem.unavailable:
            errorMessage = L10n.text("workspace.verifyAgain")
        case Problem.sourceChanged, WorkspaceStore.Failure.stale:
            obsolete = true
            errorMessage = L10n.text("workspace.sourceChanged")
        case WorkspaceStore.Failure.tooLarge, WorkspaceStore.Failure.invalid:
            errorMessage = L10n.text("workspace.cannotSave")
        case WorkspaceStore.Failure.duplicateName:
            errorMessage = L10n.text("workspace.duplicateName")
        default:
            errorMessage = L10n.text("workspace.writeFailed")
        }
    }
}
