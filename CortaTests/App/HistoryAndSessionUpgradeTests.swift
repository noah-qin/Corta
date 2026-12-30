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

import CoreGraphics
import Foundation
import Testing

@testable import Corta

/// Upgrade and reliability regressions for directory/host history (UPG-06),
/// session restore format & downgrade recovery (UPG-04), and legacy storage cleanup (UPG-07).
@MainActor
struct HistoryAndSessionUpgradeTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-hist-upg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - UPG-06: DirectoryHistoryStore & RecentHostsStore

    @Test("DirectoryHistoryStore refuses to overwrite corrupt, empty-byte, or version-0 files")
    func directoryHistoryPreservesCorruptFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let samples: [Data] = [
            Data("{bad".utf8),
            Data(),
            Data("{\"foo\":1}".utf8),
            Data("{\"version\":\"2\",\"entries\":[]}".utf8),
            Data("{\"version\":0,\"entries\":[]}".utf8),
        ]
        for (index, payload) in samples.enumerated() {
            let file = dir.appendingPathComponent("dir-\(index).json")
            try payload.write(to: file)
            let store = DirectoryHistoryStore(fileURL: file, saveDelay: 60)
            #expect(store.persistenceError != nil, "sample \(index) must be treated as unreadable")
            store.record("/tmp/new-visit")
            store.flush()
            #expect(try Data(contentsOf: file) == payload, "sample \(index) must not be overwritten")
        }

        // Valid empty forms remain writable.
        for (index, valid) in [Data("[]".utf8), Data("{\"version\":1,\"entries\":[]}".utf8)].enumerated() {
            let file = dir.appendingPathComponent("valid-\(index).json")
            try valid.write(to: file)
            let store = DirectoryHistoryStore(fileURL: file, saveDelay: 60)
            #expect(store.persistenceError == nil)
        }
    }

    @Test("RecentHostsStore refuses to overwrite corrupt or version-0 files")
    func recentHostsPreservesCorruptFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let samples: [Data] = [
            Data("{broken".utf8),
            Data(),
            Data("{\"version\":0,\"hosts\":[]}".utf8),
            Data("{\"version\":\"2\",\"hosts\":[]}".utf8),
        ]
        for (index, payload) in samples.enumerated() {
            let file = dir.appendingPathComponent("hosts-\(index).json")
            try payload.write(to: file)
            let store = RecentHostsStore(fileURL: file)
            #expect(store.persistenceError != nil, "sample \(index) must be treated as unreadable")
            if let dummy = SSHTarget.named("example.invalid") {
                store.remove(dummy)
            }
            store.flush()
            #expect(try Data(contentsOf: file) == payload, "sample \(index) must not be overwritten")
        }
    }

    @Test("DirectoryHistoryStore background load onto corrupt file does not double-count pre-load visits")
    func directoryHistoryBackgroundLoadDoesNotDoubleCount() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("directory-history.json")
        let corrupt = Data("{bad".utf8)
        try corrupt.write(to: file)

        let queue = DispatchQueue(label: "test.dir.hist.\(UUID().uuidString)")
        let store = DirectoryHistoryStore(fileURL: file, saveDelay: 60, writeQueue: queue, loadsInBackground: true)
        store.record("/tmp/pre-load")
        store.flush()
        #expect(store.history.entries["/tmp/pre-load"]?.visitCount == 1)
        #expect(!store.hasPendingSave)
        #expect(try Data(contentsOf: file) == corrupt)
    }

    // MARK: - UPG-04: Session format & downgrade recovery

    /// Transcribed minimal v1.9.2 decoder (`3574cbb472525fdccef676b3d7a9d4188c9366ca`):
    /// skips any window state whose version > 2.
    private struct LegacyV192State: Decodable {
        let version: Int
        static func readableCount(in data: Data) -> Int {
            guard let all = try? JSONDecoder().decode([LegacyV192State].self, from: data) else { return 0 }
            return all.filter { $0.version <= 2 }.count
        }
    }

    @Test("V2 first write over v1.9.2 state preserves pre-v2 recovery copy readable by v1.9.2 decoder")
    func v2FirstWritePreservesLegacyState() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let legacyJSON = """
            [{"version":2,"frame":{"x":10,"y":20,"width":800,"height":500},\
            "layout":{"pane":{"directory":"/tmp","shell":""}},"isSelectedTab":true}]
            """
        let legacyData = Data(legacyJSON.utf8)
        try legacyData.write(to: store.fileURL)
        #expect(LegacyV192State.readableCount(in: legacyData) == 1)

        let v2State = WindowState(
            frame: .init(NSRect(x: 10, y: 20, width: 900, height: 600)),
            layout: .pane(directory: "/tmp"))
        store.save([v2State])

        let savedV2 = try Data(contentsOf: store.fileURL)
        #expect(LegacyV192State.readableCount(in: savedV2) == 0, "v1.9.2 cannot directly read V2 v3 state")

        let recoveryURL = dir.appendingPathComponent("state.pre-v2.json")
        let preserved = try Data(contentsOf: recoveryURL)
        #expect(preserved == legacyData)
        #expect(LegacyV192State.readableCount(in: preserved) == 1)
    }

    @Test("Re-saving loaded legacy tabs or closing them preserves the original", arguments: [true, false])
    func legacyRoundTripPreservesOriginal(closeAll: Bool) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let original = Data("""
            [{"version":2,"frame":{"x":10,"y":20,"width":800,"height":500},\
            "layout":{"pane":{"directory":"/tmp"}},"isSelectedTab":true}]
            """.utf8)
        try original.write(to: store.fileURL)
        let loaded = store.loadUnchecked()
        try #require(loaded.first?.version == 2)
        store.save(closeAll ? [] : loaded)
        let restored = store.loadUnchecked()
        if closeAll {
            #expect(restored.isEmpty)
        } else {
            #expect(restored.first?.version == WindowState.currentVersion)
        }
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)
        store.save(restored)
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)
    }

    @Test("preserveUnreadState never overwrites an existing recovery copy with different bytes")
    func preserveUnreadDoesNotOverwriteExistingCopy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let existingCopy = Data("[{\"version\":99}]".utf8)
        let newUnread = Data("{corrupt".utf8)
        try existingCopy.write(to: store.unreadRestoreURL)
        try newUnread.write(to: store.fileURL)

        #expect(throws: (any Error).self) {
            try store.preserveUnreadState()
        }
        #expect(try Data(contentsOf: store.unreadRestoreURL) == existingCopy)
        #expect(try Data(contentsOf: store.fileURL) == newUnread)
    }

    @Test("preserveUnreadState succeeds on interrupted retry when existing copy matches byte-for-byte")
    func preserveUnreadRetryWithIdenticalBytesSucceeds() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let unread = Data("[{\"version\":99}]".utf8)
        try unread.write(to: store.unreadRestoreURL)
        try unread.write(to: store.fileURL)

        try store.preserveUnreadState()
        #expect(try Data(contentsOf: store.unreadRestoreURL) == unread)
        #expect(try Data(contentsOf: store.fileURL) == Data("[]".utf8))
    }

    @Test("V2 save aborts without touching v1.9.2 state if pre-v2 recovery copy fails or differs")
    func v2SaveAbortsWhenPreV2PreservationFailsOrDiffers() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let legacyJSON = """
            [{"version":2,"frame":{"x":10,"y":20,"width":800,"height":500},\
            "layout":{"pane":{"directory":"/tmp"}},"isSelectedTab":true}]
            """
        let legacyData = Data(legacyJSON.utf8)
        try legacyData.write(to: store.fileURL)
        let different = Data("existing-recovery".utf8)
        try different.write(to: store.downgradeRecoveryURL)

        let v2State = WindowState(
            frame: .init(NSRect(x: 10, y: 20, width: 900, height: 600)),
            layout: .pane(directory: "/tmp"))
        store.save([v2State])

        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == different)
        #expect(try Data(contentsOf: store.fileURL) == legacyData)
    }

    @Test("V2 first write over legacy state allows identical backup retry and rejects differing backup",
          arguments: [true, false])
    func v2FirstWriteWithExistingPreV2Backup(matchingBytes: Bool) throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let legacyData = Data("""
            [{"version":2,"frame":{"x":10,"y":20,"width":800,"height":500},\
            "layout":{"pane":{"directory":"/tmp"}},"isSelectedTab":true}]
            """.utf8)
        let backupData = matchingBytes ? legacyData : Data("different-backup".utf8)
        try legacyData.write(to: store.fileURL)
        try backupData.write(to: store.downgradeRecoveryURL)

        let replacement = WindowState(
            frame: .init(NSRect(x: 12, y: 24, width: 920, height: 610)),
            layout: .pane(directory: "/tmp"))
        store.save([replacement])

        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == backupData)
        let loaded = store.loadUnchecked()
        if matchingBytes {
            #expect(loaded.first?.version == WindowState.currentVersion)
            #expect(loaded.first?.frame == replacement.frame)
        } else {
            #expect(loaded.first?.version == 2)
            #expect(try Data(contentsOf: store.fileURL) == legacyData)
        }
    }

    @Test("setAsideFailedRestore never overwrites an existing failed-restore copy")
    func setAsideFailedRestoreDoesNotOverwriteExistingCopy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SessionRestore(directory: dir)
        let existingCopy = Data("old-failed".utf8)
        let currentState = Data("new-failed".utf8)
        try existingCopy.write(to: store.failedRestoreURL)
        try currentState.write(to: store.fileURL)
        store.beginRestore()

        #expect(throws: (any Error).self) {
            try store.setAsideFailedRestore()
        }
        #expect(try Data(contentsOf: store.failedRestoreURL) == existingCopy)
        #expect(try Data(contentsOf: store.fileURL) == currentState)
        #expect(store.previousRestoreFailed)
    }

    // MARK: - UPG-07: LegacyStorageCleanup preserves unmigrated space.json

    @Test("LegacyStorageCleanup preserves space.json alone, beside state.json, and with unknown content")
    func legacyCleanupPreservesSpaceJSON() throws {
        let support = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: support) }
        let space = support.appendingPathComponent("space.json")
        let state = support.appendingPathComponent("state.json")
        let payload = Data("{\"version\":9,\"spaces\":[\"work\"]}".utf8)
        try payload.write(to: space)
        try Data("[]".utf8).write(to: state)

        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: nil)
        LegacyStorageCleanup.removeRetiredItems(applicationSupport: support, developmentStage: nil)

        #expect(try Data(contentsOf: space) == payload)
        #expect(FileManager.default.fileExists(atPath: state.path))
    }
}
