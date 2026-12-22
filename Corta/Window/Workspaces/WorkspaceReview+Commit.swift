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
import Synchronization

extension WorkspaceReview {
    nonisolated private static let verifyQueue = DispatchQueue(
        label: "Corta.WorkspaceVerify", qos: .userInitiated, attributes: .concurrent)
    nonisolated private static let verifyBudget = PathProbe.Budget(limit: 8)
    nonisolated private static let inFlightProbes = Mutex<[String: [@Sendable (Bool) -> Void]]>([:])

    /// Shared bounded budget prevents unbounded OS thread leaks on stalled
    /// mounts. Keeps a key registered until the underlying worker exits so
    /// repeated checks never spawn duplicate hanging threads.
    nonisolated static func verify(_ paths: Set<String>) -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let deadline = DispatchTime.now() + .seconds(2)
        let group = DispatchGroup()
        let available = Mutex<Set<String>>([])
        for path in paths {
            group.enter()
            probeSingle(path, deadline: deadline) { ok in
                if ok { _ = available.withLock { $0.insert(path) } }
                group.leave()
            }
        }
        _ = group.wait(timeout: deadline + .milliseconds(50))
        return available.withLock { $0 }
    }

    nonisolated static func verifyAsync(_ paths: Set<String>) async -> Set<String> {
        guard !paths.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            verifyQueue.async {
                continuation.resume(returning: verify(paths))
            }
        }
    }

    nonisolated private static func probeSingle(
        _ path: String, deadline: DispatchTime, completion: @escaping @Sendable (Bool) -> Void
    ) {
        let finished = Atomic(false)
        let finish: @Sendable (Bool) -> Void = { ok in
            if finished.exchange(true, ordering: .acquiringAndReleasing) == false {
                completion(ok)
            }
        }
        let now = DispatchTime.now()
        guard now < deadline else {
            finish(false)
            return
        }
        let shouldStart = inFlightProbes.withLock { table in
            if table[path] != nil {
                table[path]?.append(finish)
                return false
            }
            table[path] = [finish]
            return true
        }
        let remaining = Int(deadline.uptimeNanoseconds - now.uptimeNanoseconds)
        verifyQueue.asyncAfter(deadline: .now() + .nanoseconds(remaining)) {
            finish(false)
        }
        guard shouldStart else { return }
        PathProbe.run {
            let ok = PathProbe.answer(
                timeout: .nanoseconds(remaining), budget: verifyBudget
            ) { PaneSpawn.directoryError(path) == 0 } ?? false
            let waiters = inFlightProbes.withLock { $0.removeValue(forKey: path) ?? [] }
            for waiter in waiters { waiter(ok) }
        }
    }

    func scheduleDirectoryCheck() {
        directoryCheckTask?.cancel()
        directoryCheckTask = Task { [weak self] in
            await self?.checkDirectories()
        }
    }

    /// A switcher hint is only for a folder the probe actually answered.
    /// A timeout or a skipped check is not evidence that the folder is gone.
    struct StartProbe: Equatable, Sendable {
        var available: Set<String>
        var checked: Set<String>
    }

    nonisolated private static let paletteProbeBudget = PathProbe.Budget(limit: 4)
    nonisolated private static let paletteProbeCache = Mutex<[String: (exists: Bool, expiry: UInt64)]>([:])
    nonisolated private static let paletteProbeTTL: UInt64 = 5_000_000_000

    nonisolated static func probe(_ paths: Set<String>) -> StartProbe {
        guard !paths.isEmpty else { return StartProbe(available: [], checked: []) }
        let now = DispatchTime.now().uptimeNanoseconds
        var available = Set<String>()
        var checked = Set<String>()
        var uncached = [String]()
        paletteProbeCache.withLock { cache in
            cache = cache.filter { $0.value.expiry > now }
            for path in paths {
                if let entry = cache[path] {
                    checked.insert(path)
                    if entry.exists { available.insert(path) }
                } else {
                    uncached.append(path)
                }
            }
        }
        guard !uncached.isEmpty, !Task.isCancelled else {
            return StartProbe(available: available, checked: checked)
        }
        let deadline = DispatchTime.now() + .seconds(2)
        let expiry = now &+ paletteProbeTTL
        let answered = Mutex<[String: Bool]>([:])
        for index in stride(from: 0, to: uncached.count, by: 4) {
            let current = DispatchTime.now()
            guard current < deadline, !Task.isCancelled else { break }
            let slice = uncached[index..<min(index + 4, uncached.count)]
            let nanos = min(500_000_000, Int(deadline.uptimeNanoseconds - current.uptimeNanoseconds))
            let group = DispatchGroup()
            for path in slice {
                group.enter()
                PathProbe.run {
                    if let exists = PathProbe.answer(
                        timeout: .nanoseconds(nanos), budget: paletteProbeBudget,
                        { PaneSpawn.directoryError(path) == 0 }
                    ) {
                        _ = answered.withLock { $0.updateValue(exists, forKey: path) }
                    }
                    group.leave()
                }
            }
            let waitLimit = min(deadline, DispatchTime.now() + .nanoseconds(nanos) + .milliseconds(25))
            _ = group.wait(timeout: waitLimit)
        }
        let results = answered.withLock { $0 }
        paletteProbeCache.withLock { cache in
            for (path, exists) in results {
                cache[path] = (exists, expiry)
                checked.insert(path)
                if exists { available.insert(path) }
            }
        }
        return StartProbe(available: available, checked: checked)
    }

    nonisolated static func probeAsync(_ paths: Set<String>) async -> StartProbe {
        guard !paths.isEmpty else { return StartProbe(available: [], checked: []) }
        return await withCheckedContinuation { continuation in
            verifyQueue.async {
                continuation.resume(returning: probe(paths))
            }
        }
    }

    static func unavailableIDs(starts: [UUID: [String]], probe: StartProbe) -> Set<UUID> {
        Set(starts.compactMap { id, folders in
            folders.contains { probe.checked.contains($0) && !probe.available.contains($0) } ? id : nil
        })
    }

    func checkDirectories() async {
        guard !obsolete else { return }
        checkGeneration += 1
        let generation = checkGeneration
        isChecking = true
        defer { if generation == checkGeneration { isChecking = false } }
        let paths = Set(rows.compactMap { $0.choice?.directory ?? $0.suggestedPath })
        let equivalencePairs: [(UUID, String, String)] = rows.compactMap { row in
            guard let saved = row.saved, saved.kind == .local, row.current.kind == .local,
                let currentDirectory = row.current.directory, let savedDirectory = saved.directory,
                currentDirectory != savedDirectory else { return nil }
            return (row.id, currentDirectory, savedDirectory)
        }
        async let availableTask = Self.verifyAsync(paths)
        async let matchesTask: [UUID: Bool] = equivalencePairs.isEmpty ? [:] : withCheckedContinuation { continuation in
            Self.verifyQueue.async {
                var resolved = [UUID: Bool]()
                for (id, current, saved) in equivalencePairs {
                    resolved[id] = PathProbe.answer(timeout: .milliseconds(500), budget: Self.verifyBudget) {
                        WorkspaceCapture.Proposal.sameDirectory(current, saved)
                    } ?? false
                }
                continuation.resume(returning: resolved)
            }
        }
        let (available, matches) = await (availableTask, matchesTask)
        guard generation == checkGeneration, !obsolete, !Task.isCancelled else { return }
        for index in rows.indices {
            rows[index].check(available)
            if let same = matches[rows[index].id] {
                rows[index].sameAsSavedDirectory = same
            }
        }
    }

    func checkDirectory(at row: Int) async {
        guard !obsolete, rows.indices.contains(row) else { return }
        var paths = Set<String>()
        if let dir = rows[row].choice?.directory { paths.insert(dir) }
        if let suggested = rows[row].suggestedPath { paths.insert(suggested) }
        let rowID = rows[row].id
        checkGeneration += 1
        let generation = checkGeneration
        isChecking = true
        defer { if generation == checkGeneration { isChecking = false } }
        let available = await Self.verifyAsync(paths)
        guard generation == checkGeneration, !obsolete, !Task.isCancelled,
            let index = rows.firstIndex(where: { $0.id == rowID }) else { return }
        rows[index].check(available)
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
        let available = await Self.verifyAsync(paths)
        guard paths == available else {
            for index in rows.indices where !rows[index].keepOffline { rows[index].check(available) }
            throw Problem.unavailable
        }
        guard isCurrent, !Task.isCancelled else { throw Problem.sourceChanged }
        let next = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WorkspaceStore.Snapshot, Error>) in
            WorkspaceStore.writeQueue.async {
                do {
                    // Runs on the dedicated serial GCD queue, never Swift's
                    // cooperative pool, so checking live state just before
                    // rename cannot starve async workers.
                    let result = try store.replace(pending, reviewing: previous, shouldCommit: {
                        DispatchQueue.main.sync { self.isCurrent }
                    })
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        if !coordinator.install(next, replacing: previous) {
            let reloadStore = coordinator.store
            Task {
                let latest = await withCheckedContinuation { continuation in
                    WorkspaceStore.writeQueue.async { continuation.resume(returning: reloadStore.load()) }
                }
                if latest.isWritable { coordinator.install(latest) }
            }
        }
        // Disk already holds `proposed`. Bind/stamp only if the live window
        // still matches this capture so we never corrupt a changed window.
        if !obsolete, let source, capture.stillMatches(source),
            coordinator.bind(proposed.id, to: source),
            capture.stamp(source, record: proposed) {
            source.refreshWorkspaceCards()
        }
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
