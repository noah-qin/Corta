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
import Foundation
import Synchronization

/// The one place the config file is read, written and watched (D10).
/// Changes write the file and apply what reads back, so a click and a
/// hand-edit take the same path.
///
/// Watches the file and the deepest existing ancestor of its directory:
/// editors save by rename, which the file's descriptor sees only as a
/// delete, and on first launch the directory may not exist yet.
@MainActor
final class ConfigurationStore {
    static let shared = ConfigurationStore(fileURL: ConfigurationStore.fileURL)

    /// Posted after any change; panes observe it, and new windows read.
    static let didChange = Notification.Name("dev.noahqin.Corta.configurationDidChange")

    /// Posted when a write fails, changes error kind, or succeeds, for the
    /// settings page.
    static let writeStatusDidChange = Notification.Name(
        "dev.noahqin.Corta.configurationWriteStatusDidChange")

    /// Posted whenever the synced file bytes or presence change on disk.
    /// Identical-byte reloads do not bump `textRevision` or post this.
    static let textRevisionDidChange = Notification.Name(
        "dev.noahqin.Corta.configurationTextRevisionDidChange")

    /// Distinguishes fresh install / loaded defaults from an unresolved or
    /// failed initial load so startup consumers never act on fallback defaults.
    enum LoadState: Equatable {
        case loading
        case missing
        case loaded
        case failed
    }

    enum ReplaceResult: Equatable {
        case replaced
        case stale
        case writeFailed(String)
    }

    typealias WriteFile = @Sendable (
        _ text: String,
        _ url: URL,
        _ maximumBytes: Int,
        _ exclusiveCreate: Bool,
        _ shouldCommit: () -> Bool
    ) throws -> Void

    var configuration = Configuration()
    var loadState: LoadState = .loading
    /// True only once the store knows the file is absent or has read valid text.
    var hasResolvedConfiguration: Bool { loadState == .missing || loadState == .loaded }
    /// Monotonic counter bumped only when `syncedText` bytes or presence change.
    private(set) var textRevision: UInt64 = 0
    /// Why the last write failed; nil after a success.
    private(set) var lastWriteError: Error?
    var lastWriteErrorSignature: String?
    /// The file exists but cannot be read as UTF-8 text (or timed out, lacked
    /// permission, or exceeded `maximumFileBytes`). Writes are refused until it
    /// can: writing would replace every setting in it with defaults.
    private(set) var readError: Error?
    /// Non-nil when an external edit modified the same key(s) as pending edits.
    var pendingConflict: ExternalConflictError?
    /// Other versions' keys, carried through writes.
    var unknownKeys: [(String, String)] = []

    var fileSource: DispatchSourceFileSystemObject?
    var directorySource: DispatchSourceFileSystemObject?
    var pendingReloadSince: TimeInterval = 0
    static let longestReloadDelay: TimeInterval = 1
    var pendingReload: DispatchWorkItem?
    /// The file's text as this store last read or wrote it; nil when it was
    /// absent. A write compares the file with it first, so an edit the
    /// watcher has not delivered yet is read in, not written over.
    private(set) var syncedText: String?

    /// Injected so tests use a temporary directory.
    let fileURL: URL

    /// `~/.config/corta/config`, unless a staged launch moved it (`AppPaths`).
    static var fileURL: URL { AppPaths.configFileURL }

    /// The largest file read or written.
    nonisolated static let maximumFileBytes = 1 << 20
    static let fileAccessTimeout: DispatchTimeInterval = .seconds(1)
    static let retryAfterTimeout: TimeInterval = 5

    let accessBudget = PathProbe.Budget(limit: 2)
    let readFile: @Sendable (URL) -> UserFile.ReadResult
    let writeFile: WriteFile
    let fileAccessTimeout: DispatchTimeInterval
    let retryDelay: TimeInterval
    var retry: DispatchWorkItem?
    var watchGeneration = 0
    var stateGeneration: UInt64 = 0
    var writePending = false
    var isDraining = false
    var quitWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    var activeAsyncReads = 0
    var idleWaiters: [CheckedContinuation<Void, Never>] = []
    var pendingMutations: [PendingMutation] = []

    struct SendableRead: @unchecked Sendable { let result: UserFile.ReadResult }

    init(
        fileURL: URL,
        readFile: @escaping @Sendable (URL) -> UserFile.ReadResult = {
            UserFile.readText(at: $0, maximumBytes: ConfigurationStore.maximumFileBytes)
        },
        writeFile: @escaping WriteFile = { text, url, maximumBytes, exclusiveCreate, shouldCommit in
            try UserFile.write(
                text, to: url, maximumBytes: maximumBytes,
                exclusiveCreate: exclusiveCreate, shouldCommit: shouldCommit)
        },
        fileAccessTimeout: DispatchTimeInterval = ConfigurationStore.fileAccessTimeout,
        retryDelay: TimeInterval = ConfigurationStore.retryAfterTimeout
    ) {
        self.fileURL = fileURL
        self.readFile = readFile
        self.writeFile = writeFile
        self.fileAccessTimeout = fileAccessTimeout
        self.retryDelay = retryDelay
        reload()
        if !(readError is TimedOutError) { startWatching() }
    }

    isolated deinit {
        pendingReload?.cancel()
        retry?.cancel()
        fileSource?.cancel()
        directorySource?.cancel()
        for waiter in quitWaiters.values { waiter.resume() }
        while !idleWaiters.isEmpty { idleWaiters.removeFirst().resume() }
    }

    // MARK: - Reading

    /// Reads the file synchronously; absent means defaults. Unreadable files
    /// keep what is in memory and refuse writes until the file reads again.
    func reload() {
        stateGeneration &+= 1
        apply(readFileBounded())
    }
}

// MARK: - Applying & Writing

extension ConfigurationStore {
    func readFileBounded() -> UserFile.ReadResult {
        let (url, read) = (fileURL, readFile)
        let answer = PathProbe.answer(timeout: fileAccessTimeout, budget: accessBudget) {
            SendableRead(result: read(url))
        }
        return answer?.result ?? .unreadable(TimedOutError())
    }

    func updateSyncedText(_ newText: String?) {
        let samePresence = (syncedText == nil) == (newText == nil)
        let sameBytes = samePresence && (syncedText ?? "").utf8.elementsEqual((newText ?? "").utf8)
        guard !sameBytes else { return }
        syncedText = newText
        textRevision &+= 1
        NotificationCenter.default.post(name: Self.textRevisionDidChange, object: self)
    }

    func apply(_ read: UserFile.ReadResult) {
        let previousLoadState = loadState
        let becameResolved = !hasResolvedConfiguration
        let text: String
        switch read {
        case .missing:
            setReadError(nil)
            loadState = .missing
            updateSyncedText(nil)
            unknownKeys = []
            let defaults = Configuration()
            let changed = configuration != defaults
            configuration = defaults
            if changed || (becameResolved && previousLoadState != .missing) {
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
            return
        case .unreadable(let error):
            loadState = .failed
            setReadError(error)
            if Self.isTransientReadError(error) || (fileSource == nil && readError != nil) {
                scheduleRetry()
            }
            return
        case .text(let contents):
            setReadError(nil)
            loadState = .loaded
            text = contents
            updateSyncedText(contents)
        }
        let (parsed, unknown) = Configuration.parse(text)
        unknownKeys = unknown
        let changed = parsed != configuration
        configuration = parsed
        if changed || (becameResolved && previousLoadState != .loaded) {
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    // MARK: - Writing

    /// Writes a change and reads it back; nothing sets `configuration`
    /// directly. A failed write normally stays queued for Retry. A modal
    /// editor retains its own draft until Save succeeds or Cancel discards it.
    @discardableResult
    func update(retainFailedEdit: Bool = true, _ mutate: @escaping (inout Configuration) -> Void) -> Bool {
        var window = NSApp?.keyWindow
        while let parent = window?.sheetParent { window = parent }
        return update(
            undoManager: window?.identifier?.rawValue == "Corta.Settings" ? window?.undoManager : nil,
            retainFailedEdit: retainFailedEdit, mutate)
    }

    @discardableResult
    func update(
        undoManager: UndoManager?, retainFailedEdit: Bool = true,
        _ mutate: @escaping (inout Configuration) -> Void
    ) -> Bool {
        // Synchronous callers require a real result. Never overwrite a queued edit
        // or silently schedule an action which its caller already reported failed.
        guard !writePending, !isDraining, !hasPendingEdits else { return false }
        syncWithFile()
        guard readError == nil else {
            noteWriteResult(readError.map { classifyReadError($0) } ?? UnreadableFileError(path: fileURL.path))
            return false
        }
        var updated = configuration
        mutate(&updated)
        guard updated != configuration else { return true }
        let previous = configuration
        let previousUnknown = unknownKeys
        let expectedText = syncedText
        configuration = updated
        switch persist(replacement: nil, expectedText: expectedText) {
        case .replaced:
            pendingMutations.removeAll()
            pendingConflict = nil
            if let undo = undoManager {
                registerUndo(in: undo, expected: configuration, restore: previous)
            }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
            return true
        case .stale:
            // persist already reloaded the external revision. Keep those
            // bytes and settings together when the editor owns the draft.
            if !retainFailedEdit, readError == nil {
                noteWriteResult(POSIXError(.ESTALE))
                return false
            }
            unknownKeys = previousUnknown
            configuration = previous
            if retainFailedEdit {
                handleSyncConflict(base: previous, mutate: mutate, undoManager: undoManager)
            }
            return false
        case .writeFailed:
            unknownKeys = previousUnknown
            configuration = previous
            if retainFailedEdit, !(lastWriteError is WriteTooLargeError) {
                pendingMutations = [PendingMutation(base: previous, mutate: mutate, undoManager: undoManager)]
            }
            return false
        }
    }

    func registerUndo(in manager: UndoManager, expected: Configuration, restore: Configuration) {
        manager.registerUndo(withTarget: self) { [weak manager] store in
            _ = store.update(undoManager: manager) { current in
                guard current == expected else {
                    store.noteWriteResult(NSError(domain: "Corta.Settings", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: L10n.text("settings.status.undoConflict"),
                    ]))
                    return
                }
                current = restore
            }
        }
        manager.setActionName(L10n.text("settings.config.title"))
    }

    /// Creates the file with current values, for Reveal in Finder and a
    /// discoverable first launch.
    @discardableResult
    func write() -> Bool {
        guard !writePending, !isDraining, !hasPendingEdits else { return false }
        syncWithFile()
        return persist(expectedText: syncedText) == .replaced
    }

    @discardableResult
    func createIfMissing() -> Bool {
        guard !writePending, !isDraining, !hasPendingEdits else { return false }
        syncWithFile()
        guard readError == nil else { return false }
        guard syncedText == nil else { return true }
        return persist(expectedText: nil) == .replaced
    }

    func syncWithFile() {
        let read = readFileBounded()
        if readError != nil || !Self.matches(read, expected: syncedText) {
            stateGeneration &+= 1
            apply(read)
        }
    }

    func persist(replacement: String? = nil, expectedText: String?) -> ReplaceResult {
        guard readError == nil else {
            let error = readError.map { classifyReadError($0) } ?? UnreadableFileError(path: fileURL.path)
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        let text = replacement ?? configuration.serialized(preserving: unknownKeys)
        guard text.utf8.count <= Self.maximumFileBytes else {
            let error = WriteTooLargeError(path: fileURL.path, maximumBytes: Self.maximumFileBytes)
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        return performBoundedWrite(text: text, expectedText: expectedText)
    }

    private func performBoundedWrite(text: String, expectedText: String?) -> ReplaceResult {
        let url = fileURL
        let mayCommit = Mutex(true)
        let staleAtCommit = Mutex(false)
        let exclusiveCreate = expectedText == nil
        var started = true
        let abandoned: @Sendable (Result<Void, any Error>) -> Void = { [weak self] late in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.writePending = false
                if case .success = late, self.readError == nil, self.pendingConflict == nil {
                    self.noteWriteResult(nil)
                }
                self.startWatching()
            }
        }
        let writeClosure: @Sendable () -> Result<Void, any Error> = { [readFile, writeFile] in
            Result {
                try writeFile(text, url, Self.maximumFileBytes, exclusiveCreate) {
                    if !Self.matches(readFile(url), expected: expectedText) {
                        staleAtCommit.withLock { $0 = true }
                        return false
                    }
                    return mayCommit.withLock { $0 }
                }
            }
        }
        let result = PathProbe.answer(
            timeout: fileAccessTimeout, budget: accessBudget, abandoned: abandoned,
            onBudgetExhausted: { started = false }, writeClosure)
        return interpretSyncWriteResult(
            result,
            context: SyncWriteContext(
                text: text, stale: staleAtCommit.withLock { $0 },
                cancelCommit: { mayCommit.withLock { $0 = false } },
                started: started, exclusiveCreate: exclusiveCreate))
    }

    private func interpretSyncWriteResult(
        _ result: Result<Void, any Error>?, context: SyncWriteContext
    ) -> ReplaceResult {
        guard let result else {
            context.cancelCommit()
            writePending = context.started
            let error = TimedOutError()
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        if context.stale {
            reload()
            return .stale
        }
        if case .failure(let error) = result {
            if let posix = error as? POSIXError, posix.code == .EEXIST, context.exclusiveCreate {
                reload()
                return .stale
            }
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        stateGeneration &+= 1
        loadState = .loaded
        updateSyncedText(context.text)
        noteWriteResult(nil)
        startWatching()
        return .replaced
    }

    func setReadError(_ error: Error?) {
        let wasUnreadable = readError != nil
        readError = error
        if let error {
            noteWriteResult(classifyReadError(error))
        } else if wasUnreadable, !hasPendingEdits {
            // A watcher reload alone cannot resolve a stopped write queue.
            noteWriteResult(nil)
        }
    }

    func noteWriteResult(_ error: Error?) {
        let signature = Self.errorSignature(error)
        let changed = lastWriteErrorSignature != signature
        lastWriteError = error
        lastWriteErrorSignature = signature
        guard changed else { return }
        NotificationCenter.default.post(name: Self.writeStatusDidChange, object: nil)
    }

    func scheduleRetry() {
        guard retry == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            self.reloadAsync { [weak self] in
                guard let self else { return }
                if self.readError == nil, self.fileSource == nil || self.directorySource == nil {
                    self.startWatching()
                }
            }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
    }
}
