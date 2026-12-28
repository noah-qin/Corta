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
import CortaPOSIX
import Synchronization

/// Reads and writes the saved arrangement in Application Support, not the
/// config file: it is state, not settings, and would churn the file on
/// every move. `restore-windows = false` stops reads and writes alike.
nonisolated struct SessionRestore: Sendable {
    /// Where the state lives: Application Support for the app, a temporary
    /// directory for a test.
    let directory: URL
    var storesSSHDestinations = false

    /// Capture the privacy choice before sending the store to a worker queue.
    @MainActor static var standard: SessionRestore {
        SessionRestore(
            directory: AppPaths.applicationSupportDirectory,
            storesSSHDestinations: ConfigurationStore.shared.configuration.restoreSSHDestinations)
    }

    var fileURL: URL { directory.appendingPathComponent("state.json") }
    var failedRestoreURL: URL { directory.appendingPathComponent("state.failed-restore.json") }
    var unreadRestoreURL: URL { directory.appendingPathComponent("state.unread.json") }
    var downgradeRecoveryURL: URL { directory.appendingPathComponent("state.pre-v2.json") }

    /// How long a launch waits for the saved directories to answer; one that
    /// has not is restored as the home directory.
    static let directoryCheckTimeout: DispatchTimeInterval = .seconds(1)

    /// The saved windows, oldest first. A malformed file counts as none:
    /// better a fresh window than a terminal that won't launch.
    func load() -> [WindowState] {
        let current = loadUnchecked()
        // All at once and bounded, but the caller waits for them: a launch goes
        // through `PathProbe.directories(among:timeout:then:)` instead.
        let existing = PathProbe.directories(
            among: current.flatMap { $0.layout.validated().directories },
            timeout: Self.directoryCheckTimeout)
        return Self.droppingMissingDirectories(current, existing: existing)
    }

    /// The saved windows of a format this build reads, their directories not
    /// yet checked. The file is Corta's own, in Application Support.
    func loadUnchecked() -> [WindowState] {
        (try? readLayout()) ?? []
    }

    private func readLayout() throws -> [WindowState] {
        let data: Data
        do {
            data = try PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        }
        let archive = try? JSONDecoder().decode(RestoreArchive.self, from: data)
        return forPersistence((archive?.states ?? []).map { saved in
            var state = saved
            state.layout = saved.layout.validated()
            return state
        })
    }

    private func forPersistence(_ states: [WindowState]) -> [WindowState] {
        guard !storesSSHDestinations else { return states }
        return states.map { saved in
            var state = saved
            state.layout = saved.layout.omittingSSHDestinations()
            return state
        }
    }

    /// Each window with what `existing` did not confirm replaced by home.
    nonisolated static func droppingMissingDirectories(
        _ states: [WindowState], existing: Set<String>
    ) -> [WindowState] {
        states.map { saved in
            var state = saved
            state.layout = saved.layout.validated().droppingMissingDirectories {
                existing.contains($0)
            }
            return state
        }
    }

    // MARK: - Surviving a crash

    /// Present only while a restore is applied. A crash during restore leaves
    /// it, and the next launch starts fresh; a crash at any other time leaves
    /// the debounced state to restore from.
    var markerURL: URL { directory.appendingPathComponent("restore-in-progress") }

    /// The previous launch died mid-restore; that layout is not retried.
    var previousRestoreFailed: Bool {
        FileManager.default.fileExists(atPath: markerURL.path)
    }

    func beginRestore() {
        try? PrivateFile.write(Data(), to: markerURL)
    }

    func endRestore() {
        try? FileManager.default.removeItem(at: markerURL)
    }

    /// What a launch does with the saved arrangement; separate from
    /// `AppDelegate` so a leftover marker can be tested as a file.
    enum RestoreDecision: Equatable, Sendable {
        case skipAfterFailure
        case nothingToRestore
        case restore([WindowState])
    }

    func decideRestore(loading load: (() -> [WindowState])? = nil) -> RestoreDecision {
        if previousRestoreFailed { return .skipAfterFailure }
        let states = load?() ?? self.load()
        return states.isEmpty ? .nothingToRestore : .restore(states)
    }

    func readRestoreDecision() throws -> RestoreDecision {
        if previousRestoreFailed { return .skipAfterFailure }
        let states = try readLayout()
        return states.isEmpty ? .nothingToRestore : .restore(states)
    }

    private struct FileStamp: Equatable, Sendable {
        var device: dev_t
        var inode: ino_t
        var modifiedSeconds: Int
        var modifiedNanos: Int
        var size: off_t

        static func read(at path: String) -> Self? {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return Self(
                device: info.st_dev, inode: info.st_ino,
                modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec,
                size: info.st_size)
        }
    }

    private static let lastWrittenStamps = Mutex<[String: FileStamp]>([:])

    private var hasUnchangedOwnWrite: Bool {
        guard let expected = Self.lastWrittenStamps.withLock({ $0[fileURL.path] }),
            let current = FileStamp.read(at: fileURL.path)
        else { return false }
        return expected == current
    }

    private func recordOwnWrite() {
        let stamp = FileStamp.read(at: fileURL.path)
        Self.lastWrittenStamps.withLock { $0[fileURL.path] = stamp }
    }

    func save(_ states: [WindowState]) {
        // Keep the last usable arrangement if the reader would skip any tabs.
        guard states.count <= RestoreArchive.maximumStates else { return }
        let url = fileURL
        let outgoing = forPersistence(states)
        if !hasUnchangedOwnWrite {
            guard preserveLegacyStateIfNeeded() else { return }
        }
        do {
            let data = try JSONEncoder().encode(outgoing)
            guard data.count <= Self.maximumStateBytes else { return }
            // Owner-only, as `recent-hosts.json`: directories say where you work.
            try PrivateFile.write(data, to: url)
            recordOwnWrite()
        } catch {
            // Losing the arrangement is not worth interrupting a quit for.
        }
    }

    /// Refuses to overwrite unreadable/newer files, and preserves a readable
    /// v0–v2 layout to `state.pre-v2.json` (never clobbering an existing copy)
    /// before V2 replaces the live layout. A decoded window still carries its
    /// input version in memory, but encoding it always emits the new format.
    /// An empty replacement would also discard the last legacy layout.
    private func preserveLegacyStateIfNeeded() -> Bool {
        let existing: Data?
        do {
            existing = try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch {
            return false
        }
        guard let existing else { return true }
        guard let archive = try? JSONDecoder().decode(RestoreArchive.self, from: existing),
            !archive.hasUnsupportedState
        else { return false }
        let isLegacy = !archive.states.isEmpty && archive.states.allSatisfy { $0.version <= 2 }
        guard isLegacy else { return true }
        do {
            try Self.writeRecoveryCopyIfAbsentOrMatching(existing, to: downgradeRecoveryURL)
            return true
        } catch {
            return false
        }
    }

    private static func writeRecoveryCopyIfAbsentOrMatching(_ data: Data, to url: URL) throws {
        do {
            try PrivateFile.writeIfAbsent(data, to: url)
        } catch let error as POSIXError where error.code == .EEXIST {
            guard let existing = try? PrivateFile.read(url, maximumBytes: Self.maximumStateBytes),
                existing == data
            else { throw error }
        }
    }

    /// The largest arrangement read: windows, tabs and splits as JSON are
    /// kilobytes.
    static let maximumStateBytes = 8 << 20

    /// The file on disk has a window from a newer format. Read as the layout
    /// is — no link followed, bounded in time and size — and a file that
    /// cannot be read counts as one: it is not written over unseen.
    func holdsNewerState() -> Bool {
        let data: Data?
        do {
            data = try PrivateFile.readBounded(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch {
            return true
        }
        guard let data else { return false }
        guard let archive = try? JSONDecoder().decode(RestoreArchive.self, from: data) else { return true }
        return archive.hasUnsupportedState
    }

    /// Restore turned off: the arrangement and the mid-restore marker both
    /// go — a marker left behind made the next launch with restore on skip
    /// an arrangement that never failed. A failed restore's set-aside copy
    /// stays, for recovery by hand.
    func clear() {
        _ = Self.lastWrittenStamps.withLock { $0.removeValue(forKey: fileURL.path) }
        try? FileManager.default.removeItem(at: fileURL)
        endRestore()
    }

    /// Keep the most recent failed arrangement for manual recovery without
    /// overwriting an existing recovery copy. The marker is cleared only after
    /// moving the layout out of the restore path.
    func setAsideFailedRestore() throws {
        _ = Self.lastWrittenStamps.withLock { $0.removeValue(forKey: fileURL.path) }
        if renamex_np(fileURL.path, failedRestoreURL.path, UInt32(RENAME_EXCL)) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        endRestore()
    }

    /// Keep a file this build could not read in full, then rewrite the live
    /// file with the windows it could restore so later saves are not frozen.
    /// Reads and decodes once, and guards the replace against concurrent writers.
    func preserveUnreadState() throws {
        let data: Data
        do {
            data = try PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        }
        let decoded = try? JSONDecoder().decode(RestoreArchive.self, from: data)
        guard decoded == nil || decoded?.hasUnsupportedState == true else { return }
        let readable = forPersistence((decoded?.states ?? []).map { saved in
            var state = saved
            state.layout = saved.layout.validated()
            return state
        })
        let encoded = try JSONEncoder().encode(readable)
        guard encoded.count <= Self.maximumStateBytes else { return }
        try PrivateFile.createDirectory(at: directory)
        let lockURL = directory.appendingPathComponent(".state.lock")
        let lockFD = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { return }
        defer { close(lockFD) }
        _ = makeOwnerOnly(descriptor: lockFD)
        var locked: Int32
        repeat { locked = flock(lockFD, LOCK_EX | LOCK_NB) } while locked < 0 && errno == EINTR
        guard locked == 0 else { return }
        defer { flock(lockFD, LOCK_UN) }
        guard (try? PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)) == data else { return }
        try Self.writeRecoveryCopyIfAbsentOrMatching(data, to: unreadRestoreURL)
        try PrivateFile.replace(at: fileURL, with: encoded, shouldCommit: {
            (try? PrivateFile.read(fileURL, maximumBytes: Self.maximumStateBytes)) == data
        }, prepare: { makeOwnerOnly(descriptor: $0) })
        recordOwnWrite()
    }
}
