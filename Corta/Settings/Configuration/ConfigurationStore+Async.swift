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
import Synchronization

extension ConfigurationStore {
    nonisolated final class Cancellation: Sendable {
        let flag = Mutex(false)
    }

    struct PendingMutation {
        let id = UUID()
        var base: Configuration
        let cancelled = Cancellation()
        let mutate: (inout Configuration) -> Void
        let undoManager: UndoManager?
    }

    struct AsyncCommit {
        let text: String
        let expectedText: String?
        let mergedConfig: Configuration
        let previousConfig: Configuration
        let pendingMutation: PendingMutation
        let rebaseAttempts: Int
    }

    var hasPendingEdits: Bool { !pendingMutations.isEmpty }
    var hasConflict: Bool { pendingConflict != nil }

    /// Non-blocking reload off `@MainActor`. Late results from superseded
    /// generations are discarded without mutating newer state.
    func reloadAsync(completion: (@MainActor () -> Void)? = nil) {
        let generation = stateGeneration &+ 1
        stateGeneration = generation
        activeAsyncReads += 1
        let (url, read, timeout, budget) = (fileURL, readFile, fileAccessTimeout, accessBudget)
        PathProbe.run { [weak self] in
            let answer = PathProbe.answer(timeout: timeout, budget: budget) {
                SendableRead(result: read(url))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.activeAsyncReads -= 1
                    self.resumeIdleWaitersIfIdle()
                    completion?()
                }
                guard self.stateGeneration == generation else { return }
                self.apply(answer?.result ?? .unreadable(TimedOutError()))
            }
        }
    }

    /// Waits until no async reload or queued save drain is in flight.
    func waitForIdle() async {
        guard isDraining || activeAsyncReads > 0 else { return }
        await withCheckedContinuation { continuation in
            idleWaiters.append(continuation)
        }
    }

    func resumeIdleWaitersIfIdle() {
        guard !isDraining, activeAsyncReads == 0, !idleWaiters.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Enqueues a non-blocking mutation to execute in FIFO order off `@MainActor`.
    /// Overlapping saves never drop or reorder edits.
    func enqueueUpdate(
        undoManager: UndoManager? = nil, _ mutate: @escaping (inout Configuration) -> Void
    ) {
        let start = pendingMutations.isEmpty
        var base = configuration
        if let previous = pendingMutations.last {
            base = previous.base
            previous.mutate(&base)
        }
        pendingMutations.append(PendingMutation(base: base, mutate: mutate, undoManager: undoManager))
        // A failed write stays at the front until the user retries or cancels.
        if start { drainPendingQueue() }
    }

    /// Retries any preserved pending edits over the latest file on disk, or
    /// performs a plain `write()` when nothing is queued.
    @discardableResult
    func retryPendingEdits() -> Bool {
        guard hasPendingEdits else { return write() }
        guard !isDraining, !writePending else { return false }
        // The user accepts the version they have seen, never a later edit.
        if hasConflict { pendingMutations[0].base = configuration }
        pendingConflict = nil
        drainPendingQueue()
        return true
    }

    /// Discards preserved pending edits and conflict state, adopting the latest
    /// on-disk file without modifying it.
    func cancelPendingEdits() {
        pendingMutations.first?.cancelled.flag.withLock { $0 = true }
        pendingMutations.removeAll()
        pendingConflict = nil
        noteWriteResult(nil)
        reloadAsync()
        finishDraining()
    }

    func handleSyncConflict(
        base: Configuration, mutate: @escaping (inout Configuration) -> Void, undoManager: UndoManager?
    ) {
        let diskRead = readFileBounded()
        stateGeneration &+= 1
        apply(diskRead)
        guard readError == nil else {
            pendingMutations = [PendingMutation(base: base, mutate: mutate, undoManager: undoManager)]
            return
        }
        var pending = base
        mutate(&pending)
        let conflicts = Configuration.conflictingKeys(base: base, disk: configuration, pending: pending)
        pendingMutations = [PendingMutation(base: base, mutate: mutate, undoManager: undoManager)]
        if conflicts.isEmpty {
            drainPendingQueue()
        } else {
            recordConflict()
        }
    }

    func drainPendingQueue() {
        guard !isDraining, !pendingMutations.isEmpty else { return }
        isDraining = true
        processNextPendingMutation(rebaseAttempts: 0)
    }

    private func processNextPendingMutation(rebaseAttempts: Int) {
        guard let next = pendingMutations.first else {
            finishDraining()
            return
        }
        let generation = stateGeneration &+ 1
        stateGeneration = generation
        let (url, read, timeout, budget) = (fileURL, readFile, fileAccessTimeout, accessBudget)
        PathProbe.run { [weak self] in
            // A cancelled read and the reload it triggered can still occupy
            // both slots. Only the save worker waits, within its I/O deadline.
            let readAnswer = PathProbe.answer(timeout: timeout, budget: budget, waitForBudget: true) {
                SendableRead(result: read(url))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyDiskAndCommit(
                    readAnswer?.result ?? .unreadable(TimedOutError()),
                    generation: generation,
                    next: next,
                    rebaseAttempts: rebaseAttempts)
            }
        }
    }

    private func applyDiskAndCommit(
        _ diskRead: UserFile.ReadResult,
        generation: UInt64,
        next: PendingMutation,
        rebaseAttempts: Int
    ) {
        guard pendingMutations.first?.id == next.id else { return }
        guard stateGeneration == generation else {
            retryOrRecordConflict(rebaseAttempts: rebaseAttempts)
            return
        }
        apply(diskRead)
        guard readError == nil else {
            finishDraining()
            return
        }
        let diskConfig = configuration
        var pending = next.base
        next.mutate(&pending)
        let conflicts = Configuration.conflictingKeys(base: next.base, disk: diskConfig, pending: pending)
        if !conflicts.isEmpty {
            recordConflict()
            finishDraining()
            return
        }
        var merged = diskConfig
        next.mutate(&merged)
        if merged == diskConfig {
            pendingMutations.removeFirst()
            noteWriteResult(nil)
            processNextPendingMutation(rebaseAttempts: 0)
            return
        }
        let serialized = merged.serialized(preserving: unknownKeys)
        guard serialized.utf8.count <= Self.maximumFileBytes else {
            // Retry can rebase this edit after the file has been shortened.
            noteWriteResult(WriteTooLargeError(path: fileURL.path, maximumBytes: Self.maximumFileBytes))
            finishDraining()
            return
        }
        commitAsync(AsyncCommit(
            text: serialized, expectedText: syncedText, mergedConfig: merged,
            previousConfig: diskConfig, pendingMutation: next, rebaseAttempts: rebaseAttempts))
    }

    private func commitAsync(_ commit: AsyncCommit) {
        let (url, read, write, timeout, budget) = (fileURL, readFile, writeFile, fileAccessTimeout, accessBudget)
        let staleFlag = Mutex(false)
        let mayCommit = Mutex(true)
        let cancelled = commit.pendingMutation.cancelled
        let exclusiveCreate = commit.expectedText == nil
        stateGeneration &+= 1
        let writeClosure: @Sendable () -> Result<Void, any Error> = {
            Result {
                try write(commit.text, url, Self.maximumFileBytes, exclusiveCreate) {
                    if !Self.matches(read(url), expected: commit.expectedText) {
                        staleFlag.withLock { $0 = true }
                        return false
                    }
                    return mayCommit.withLock { $0 } && !cancelled.flag.withLock { $0 }
                }
            }
        }
        PathProbe.run { [weak self] in
            let answer = PathProbe.answer(timeout: timeout, budget: budget, waitForBudget: true) { writeClosure() }
            // Revoke the write on the worker as soon as it times out. Only
            // immutable results cross back to the main actor.
            if case nil = answer { mayCommit.withLock { $0 = false } }
            let stale = staleFlag.withLock { $0 }
            Task { @MainActor [weak self] in
                self?.finishAsyncCommit(answer, stale: stale, commit: commit)
            }
        }
    }

    private func finishAsyncCommit(
        _ answer: Result<Void, any Error>?,
        stale: Bool,
        commit: AsyncCommit
    ) {
        guard pendingMutations.first?.id == commit.pendingMutation.id else {
            if case .success = answer, !isDraining { reloadAsync() }
            return
        }
        let exclusiveCreate = commit.expectedText == nil
        guard let answer else {
            noteWriteResult(TimedOutError())
            finishDraining()
            return
        }
        if stale {
            retryOrRecordConflict(rebaseAttempts: commit.rebaseAttempts)
            return
        }
        switch answer {
        case .failure(let error):
            if let posix = error as? POSIXError, posix.code == .EEXIST, exclusiveCreate {
                retryOrRecordConflict(rebaseAttempts: commit.rebaseAttempts)
                return
            }
            noteWriteResult(error)
            finishDraining()
        case .success:
            completeAsyncCommit(commit)
        }
    }

    private func retryOrRecordConflict(rebaseAttempts: Int) {
        if rebaseAttempts < 3 {
            processNextPendingMutation(rebaseAttempts: rebaseAttempts + 1)
        } else {
            recordConflict()
            finishDraining()
        }
    }

    private func completeAsyncCommit(_ commit: AsyncCommit) {
        pendingMutations.removeFirst()
        pendingConflict = nil
        configuration = commit.mergedConfig
        loadState = .loaded
        stateGeneration &+= 1
        updateSyncedText(commit.text)
        noteWriteResult(nil)
        if let undo = commit.pendingMutation.undoManager {
            registerUndo(in: undo, expected: commit.mergedConfig, restore: commit.previousConfig)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        startWatching()
        processNextPendingMutation(rebaseAttempts: 0)
    }

    private func recordConflict() {
        let error = ExternalConflictError(path: fileURL.path)
        pendingConflict = error
        noteWriteResult(error)
    }

    /// Only the writer matters at quit. A file watcher can keep scheduling
    /// reads, and a stopped queue may still hold edits for an explicit retry.
    func unsavedSettingsReason(until deadline: DispatchTime) async -> String? {
        if isDraining, DispatchTime.now() < deadline {
            let id = UUID()
            await withCheckedContinuation { continuation in
                quitWaiters[id] = continuation
                DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                    self?.quitWaiters.removeValue(forKey: id)?.resume()
                }
            }
        }
        guard hasPendingEdits else { return nil }
        return isDraining ? writeFailureMessage(for: TimedOutError()) : writeFailureMessage
    }

    private func finishDraining() {
        isDraining = false
        let waiting = quitWaiters
        quitWaiters.removeAll()
        for waiter in waiting.values { waiter.resume() }
        resumeIdleWaitersIfIdle()
    }
}

extension ConfigurationStore {
    /// The status row and quit alert use Corta's language even when Foundation
    /// describes a file system error in a different system language.
    var writeFailureMessage: String {
        if let pendingConflict { return pendingConflict.localizedDescription }
        return writeFailureMessage(for: lastWriteError ?? readError)
    }

    private func writeFailureMessage(for error: Error?) -> String {
        L10n.format("settings.status.writeFailed", Self.writeFailureReason(error, path: fileURL.path))
    }

    static func writeFailureReason(_ error: Error?, path: String) -> String {
        guard let error else { return L10n.text("settings.status.writeFailedUnknown") }
        switch error {
        case is TimedOutError, is PermissionDeniedError, is UnreadableFileError,
             is WriteTooLargeError, is UserFile.TooLargeError, is ExternalConflictError:
            return error.localizedDescription
        default:
            break
        }

        // Directory creation can wrap a POSIX cause in a generic Cocoa error.
        // Bound traversal even for a malformed chain of underlying errors.
        var cause = error as NSError
        for _ in 0..<8 {
            switch (cause.domain, cause.code) {
            case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)),
                 (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue):
                return L10n.format("settings.status.writePermissionDenied", path)
            case (NSPOSIXErrorDomain, Int(ENOSPC)), (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue):
                return L10n.format("settings.status.writeOutOfSpace", path)
            case (NSPOSIXErrorDomain, Int(ETIMEDOUT)), (NSURLErrorDomain, NSURLErrorTimedOut):
                return L10n.text("settings.status.configTimedOut")
            case ("Corta.Settings", 1):
                return L10n.text("settings.status.undoConflict")
            default:
                break
            }
            guard let underlying = cause.userInfo[NSUnderlyingErrorKey] as? Error else { break }
            cause = underlying as NSError
        }
        return L10n.format("settings.status.writeErrorDetail", "\(cause.domain) \(cause.code)")
    }
}
