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

// MARK: - Error Types

extension ConfigurationStore {
    struct TimedOutError: LocalizedError {
        var errorDescription: String? { L10n.text("settings.status.configTimedOut") }
    }

    struct PermissionDeniedError: LocalizedError {
        let path: String
        var errorDescription: String? { L10n.format("settings.status.configPermissionDenied", path) }
    }

    struct UnreadableFileError: LocalizedError {
        let path: String
        var errorDescription: String? { L10n.format("settings.status.configUnreadable", path) }
    }

    struct WriteTooLargeError: LocalizedError {
        let path: String
        let maximumBytes: Int
        var errorDescription: String? {
            L10n.format(
                "settings.status.configWriteTooLarge", path,
                ByteCountFormatter.string(fromByteCount: Int64(maximumBytes), countStyle: .binary))
        }
    }

    struct ExternalConflictError: LocalizedError {
        let path: String
        var errorDescription: String? { L10n.text("settings.status.configConflict") }
    }

    func classifyReadError(_ error: Error) -> Error {
        if let tooLarge = error as? UserFile.TooLargeError { return tooLarge }
        if let timeout = error as? TimedOutError { return timeout }
        if let posix = error as? POSIXError, posix.code == .EACCES || posix.code == .EPERM {
            return PermissionDeniedError(path: fileURL.path)
        }
        return UnreadableFileError(path: fileURL.path)
    }

    static func isTransientReadError(_ error: Error) -> Bool {
        if error is TimedOutError { return true }
        if let posix = error as? POSIXError {
            return posix.code == .EACCES || posix.code == .EPERM || posix.code == .EIO
        }
        return false
    }

    static func errorSignature(_ error: Error?) -> String? {
        guard let error else { return nil }
        return "\(String(reflecting: type(of: error))):\(error.localizedDescription)"
    }
}

// MARK: - Watching & Import

extension ConfigurationStore {
    struct SyncWriteContext {
        let text: String
        let stale: Bool
        let cancelCommit: () -> Void
        let started: Bool
        let exclusiveCreate: Bool
    }

    func startWatching() {
        fileSource?.cancel()
        directorySource?.cancel()
        fileSource = nil
        directorySource = nil
        let (file, directory) = (fileURL, fileURL.deletingLastPathComponent())
        let timeout = fileAccessTimeout
        let budget = accessBudget
        watchGeneration += 1
        let generation = watchGeneration
        PathProbe.run { [weak self] in
            let closeLate: @Sendable (WatchDescriptors) -> Void = { $0.closeBoth() }
            let opened = PathProbe.answer(timeout: timeout, budget: budget, abandoned: closeLate) {
                WatchDescriptors(
                    file: open(file.path, O_EVTONLY | O_CLOEXEC),
                    directory: open(Self.deepestExistingDirectory(under: directory).path, O_EVTONLY | O_CLOEXEC))
            }
            Task { @MainActor [weak self] in
                guard let self, self.watchGeneration == generation else {
                    opened?.closeBoth()
                    return
                }
                guard let opened else {
                    self.scheduleRetry()
                    return
                }
                self.fileSource = self.watch(opened.file, mask: [.write, .extend, .delete, .rename, .attrib])
                self.directorySource = self.watch(
                    opened.directory, mask: [.write, .delete, .rename, .attrib])
                self.reloadAfterWatchInstallation(generation: generation)
            }
        }
    }

    private func reloadAfterWatchInstallation(generation: Int) {
        let capturedState = stateGeneration
        let (url, read, timeout, budget) = (fileURL, readFile, fileAccessTimeout, accessBudget)
        activeAsyncReads += 1
        PathProbe.run { [weak self] in
            let result = PathProbe.answer(timeout: timeout, budget: budget) {
                SendableRead(result: read(url))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.activeAsyncReads -= 1
                    self.resumeIdleWaitersIfIdle()
                }
                guard self.watchGeneration == generation,
                    self.stateGeneration == capturedState,
                    !self.isDraining
                else { return }
                self.apply(result?.result ?? .unreadable(TimedOutError()))
            }
        }
    }

    private struct WatchDescriptors: Sendable {
        let file: Int32
        let directory: Int32
        nonisolated func closeBoth() {
            if file >= 0 { close(file) }
            if directory >= 0 { close(directory) }
        }
    }

    private nonisolated static func deepestExistingDirectory(under url: URL) -> URL {
        var url = url
        while url.pathComponents.count > 1,
              !FileManager.default.fileExists(atPath: url.path)
        {
            url = url.deletingLastPathComponent()
        }
        return url
    }

    private func watch(_ descriptor: Int32, mask: DispatchSource.FileSystemEvent)
        -> DispatchSourceFileSystemObject?
    {
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: mask, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.pendingReload != nil, now - self.pendingReloadSince >= Self.longestReloadDelay { return }
            if self.pendingReload == nil { self.pendingReloadSince = now }
            self.pendingReload?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.pendingReload = nil
                self?.startWatching()
            }
            self.pendingReload = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    struct ImportSnapshot {
        let configuration: Configuration
        let text: String?
    }

    nonisolated static func matches(_ read: UserFile.ReadResult, expected: String?) -> Bool {
        switch (read, expected) {
        case (.missing, nil): true
        case (.text(let text), .some(let original)): text.utf8.elementsEqual(original.utf8)
        default: false
        }
    }

    func snapshotForImport() -> ImportSnapshot? {
        guard !writePending, !isDraining, !hasPendingEdits else { return nil }
        syncWithFile()
        guard readError == nil else { return nil }
        return ImportSnapshot(configuration: configuration, text: syncedText)
    }

    func replaceForImportResult(_ text: String, expecting expected: String?) -> ReplaceResult {
        guard text.utf8.count <= Self.maximumFileBytes else {
            let error = WriteTooLargeError(path: fileURL.path, maximumBytes: Self.maximumFileBytes)
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        guard !writePending, !isDraining, !hasPendingEdits else {
            let error = TimedOutError()
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        syncWithFile()
        guard readError == nil else {
            let error = readError.map { classifyReadError($0) } ?? UnreadableFileError(path: fileURL.path)
            noteWriteResult(error)
            return .writeFailed(error.localizedDescription)
        }
        let samePresence = (syncedText == nil) == (expected == nil)
        guard samePresence, (syncedText ?? "").utf8.elementsEqual((expected ?? "").utf8) else {
            return .stale
        }
        let outcome = persist(replacement: text, expectedText: expected)
        if outcome == .replaced { apply(.text(text)) }
        return outcome
    }

    func replaceForImport(_ text: String, expecting expected: String?) -> Bool {
        replaceForImportResult(text, expecting: expected) == .replaced
    }
}
