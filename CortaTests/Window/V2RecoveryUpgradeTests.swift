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
import Testing

@testable import Corta

@MainActor
struct V2RecoveryUpgradeTests {
    // v1.9.2 (3574cbb), WindowState and PaneLayout. Preserve the original
    // formatting and destination even when the live layout omits the host.
    private let legacyTab = """
        {"version":2,"id":"tab-A","customTabTitle":"Before",
         "frame":{"x":10,"y":20,"width":800,"height":500},
         "layout":{"split":{"vertical":true,"position":0.375,
           "first":{"pane":{"directory":"/fixture/project","isFocused":true}},
           "second":{"pane":{"remote":{"target":"build.invalid"},"isFocused":false}}}},
         "isSelectedTab":true}
        """
    private var original: Data { Data("[\n\(legacyTab)\n]\n".utf8) }

    private func upgradeTwice(_ store: SessionRestore) throws {
        try original.write(to: store.fileURL)
        let loaded = store.loadUnchecked()
        try #require(loaded.count == 1)
        var tab = loaded[0]
        try #require(tab.version == 2 && tab.id == "tab-A")
        #expect(tab.layout == .split(
            vertical: true, position: 0.375,
            first: .pane(directory: "/fixture/project", isFocused: true),
            second: .pane(directory: nil, remote: .launcher)))
        #expect(try Data(contentsOf: store.fileURL) == original)
        #expect(!FileManager.default.fileExists(atPath: store.downgradeRecoveryURL.path))

        store.save(loaded)
        tab.version = WindowState.currentVersion
        try #require(tab.version > 2 && store.loadUnchecked() == [tab])
        let first = try Data(contentsOf: store.fileURL)
        #expect(first.range(of: Data("build.invalid".utf8)) == nil)
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)

        tab.customTabTitle = "After"
        store.save([tab])
        #expect(store.loadUnchecked() == [tab])
        #expect(try Data(contentsOf: store.fileURL) != first)
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)
    }

    enum Rollback: CaseIterable {
        case restored, reformatted, edited
    }

    @Test("Re-upgrade reuses only a byte-identical pre-v2 copy", arguments: Rollback.allCases)
    func reupgrade(after rollback: Rollback) throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        try upgradeTwice(store)

        // Rollback starts by restoring the copy. v1.9.2 skips the newer tab.
        let backup = try Data(contentsOf: store.downgradeRecoveryURL)
        try PrivateFile.write(backup, to: store.fileURL)
        let legacy: Data
        switch rollback {
        case .restored: legacy = backup
        case .reformatted: legacy = Data("[\(legacyTab)]".utf8)
        case .edited: legacy = Data("[\(legacyTab.replacingOccurrences(of: "Before", with: "Edited"))]".utf8)
        }
        if rollback != .restored { try PrivateFile.write(legacy, to: store.fileURL) }

        let next = SessionRestore(directory: root)
        let loaded = next.loadUnchecked()
        try #require(loaded.count == 1 && loaded.first?.version == 2)
        #expect(loaded.first?.customTabTitle == (rollback == .edited ? "Edited" : "Before"))
        #expect(try Data(contentsOf: next.fileURL) == legacy)
        next.save(loaded)
        if rollback == .restored {
            var expected = loaded[0]
            expected.version = WindowState.currentVersion
            #expect(next.loadUnchecked() == [expected])
            #expect(try Data(contentsOf: next.fileURL) != legacy)
        } else {
            #expect(try Data(contentsOf: next.fileURL) == legacy)
            next.save([])
            #expect(try Data(contentsOf: next.fileURL) == legacy)
        }
        #expect(try Data(contentsOf: next.downgradeRecoveryURL) == original)
    }

    @Test("A broken v2 sibling belongs in the unread archive even when the other tab loads")
    func partiallyReadableLegacyArchive() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        let mixed = Data(#"[\#(legacyTab),{"version":2,"frame":false}]"#.utf8)
        try mixed.write(to: store.fileURL)
        let readable = store.loadUnchecked()
        try #require(readable.count == 1 && readable.first?.version == 2)
        store.save(readable)
        #expect(try Data(contentsOf: store.fileURL) == mixed)
        #expect(!FileManager.default.fileExists(atPath: store.downgradeRecoveryURL.path))

        try store.preserveUnreadState()
        var expected = readable[0]
        expected.version = WindowState.currentVersion
        #expect(store.loadUnchecked() == [expected])
        #expect(try Data(contentsOf: store.unreadRestoreURL) == mixed)
        store.save([])
        #expect(try Data(contentsOf: store.fileURL) == Data("[]".utf8))
        #expect(try Data(contentsOf: store.unreadRestoreURL) == mixed)
        #expect(!FileManager.default.fileExists(atPath: store.downgradeRecoveryURL.path))
    }

    @Test("A blocked pre-v2 destination prevents replacement of the legacy file")
    func backupCannotBeCreated() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        try original.write(to: store.fileURL)
        try PrivateFile.createDirectory(at: store.downgradeRecoveryURL)
        let sentinel = store.downgradeRecoveryURL.appendingPathComponent("occupied")
        let contents = Data([0, 1, 255])
        try contents.write(to: sentinel)
        store.save([])
        #expect(try Data(contentsOf: store.fileURL) == original)
        #expect(try Data(contentsOf: sentinel) == contents)
    }

    // SessionRestore.save has no injectable writer. Fail the shared atomic
    // commit after staging bytes, then retry through the actual store.
    @Test("Out of space before either rename leaves the upgrade retryable", arguments: [false, true])
    func atomicWriteOutOfSpace(backupCommitted: Bool) throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionRestore(directory: root)
        try original.write(to: store.fileURL)
        let loaded = store.loadUnchecked()
        try #require(loaded.first?.version == 2)
        if backupCommitted { try PrivateFile.writeIfAbsent(original, to: store.downgradeRecoveryURL) }
        let target = backupCommitted ? store.fileURL : store.downgradeRecoveryURL
        let bytes = backupCommitted ? try JSONEncoder().encode(loaded) : original
        #expect(throws: POSIXError(.ENOSPC)) {
            try PrivateFile.replace(at: target, with: bytes, commit: { temporary, destination in
                #expect(destination == target)
                #expect(try Data(contentsOf: temporary) == bytes)
                throw POSIXError(.ENOSPC)
            }, prepare: { _ in 0 })
        }
        #expect(try Data(contentsOf: store.fileURL) == original)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!names.contains(where: PrivateFile.isTemporaryName))
        if backupCommitted {
            #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)
        } else {
            #expect(!names.contains(store.downgradeRecoveryURL.lastPathComponent))
        }

        store.save(loaded)
        #expect(store.loadUnchecked().first?.version == WindowState.currentVersion)
        #expect(try Data(contentsOf: store.downgradeRecoveryURL) == original)
    }
}
