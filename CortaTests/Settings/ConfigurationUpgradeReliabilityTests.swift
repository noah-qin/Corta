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
import Testing

@testable import Corta

/// Upgrade and reliability regressions for configuration readability (UPG-02),
/// write-side UTF-8 byte limits (UPG-03), and slow/concurrent edits (B08).
@MainActor
struct ConfigurationUpgradeReliabilityTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-cfg-upg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class FakeUpdaterBackend: UpdateController.Backend {
        var autoCheckChanges: [Bool] = []
        var automaticallyChecksForUpdates: Bool = true {
            didSet { autoCheckChanges.append(automaticallyChecksForUpdates) }
        }
        var canCheckForUpdates = true
        var startCount = 0
        var checkCount = 0
        var onCanCheckForUpdatesChange: (@MainActor () -> Void)?
        var onUpdateCycleFinished: (@MainActor (Error?) -> Void)?

        func start() throws { startCount += 1 }
        func checkForUpdates(_ sender: Any?) { checkCount += 1 }
    }

    // MARK: - UPG-02: First-load failure classification & unknown state

    @Test("no-op update while config file is unreadable returns false")
    func noOpUpdateWhileUnreadableReturnsFalse() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let badBytes = Data([0xFF, 0xFE, 0x0A])
        try badBytes.write(to: file)

        let store = ConfigurationStore(fileURL: file)
        #expect(store.readError != nil)
        #expect(!store.hasResolvedConfiguration)
        #expect(store.loadState == .failed)
        let result = store.update { $0.bell = Configuration().bell }
        #expect(!result)
        #expect(try Data(contentsOf: file) == badBytes)
    }

    @Test("timed out initial read preserves timeout error message instead of UTF-8 error")
    func timedOutInitialReadPreservesTimeoutError() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let release = Mutex(false)
        defer { release.withLock { $0 = true } }
        let store = ConfigurationStore(
            fileURL: file,
            readFile: { _ in
                while !release.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
                return .missing
            },
            fileAccessTimeout: .milliseconds(60),
            retryDelay: 60)
        #expect(store.readError is ConfigurationStore.TimedOutError)
        #expect(store.lastWriteError is ConfigurationStore.TimedOutError)
        #expect(!store.hasResolvedConfiguration)
    }

    @Test("permission denied initial read is not reported as UTF-8 error")
    func permissionDeniedReadIsDistinctFromUTF8() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let store = ConfigurationStore(
            fileURL: file,
            readFile: { _ in .unreadable(POSIXError(.EACCES)) },
            retryDelay: 60)
        #expect(store.readError != nil)
        #expect(store.lastWriteError is ConfigurationStore.PermissionDeniedError)
        let message = store.lastWriteError?.localizedDescription ?? ""
        #expect(!message.contains("UTF-8"))
    }

    @Test("UpdateController does not start or apply defaults while config is unreadable")
    func updateControllerDefersUntilConfigResolves() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try Data([0xFF, 0xFE]).write(to: file)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let fake = FakeUpdaterBackend()
        let updater = UpdateController(buildType: .release, store: store, makeBackend: { fake })
        #expect(fake.startCount == 0)
        #expect(fake.autoCheckChanges.isEmpty, "must not push fallback default true while unreadable")

        // Recover with explicit false.
        try "update-auto-check = false\n".write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.hasResolvedConfiguration)
        #expect(fake.startCount == 1)
        #expect(fake.autoCheckChanges == [false])
        _ = updater
    }

    @Test("recovery to defaults notifies deferred observers even when config equals defaults")
    func recoveryToDefaultsNotifiesDeferredObservers() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try Data([0xFF, 0xFE]).write(to: file)

        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let fake = FakeUpdaterBackend()
        let updater = UpdateController(buildType: .release, store: store, makeBackend: { fake })
        #expect(fake.startCount == 0)

        // Write an empty valid file matching defaults.
        try Data().write(to: file)
        store.reload()
        #expect(store.loadState == .loaded)
        #expect(fake.startCount == 1)
        #expect(fake.autoCheckChanges == [true])
        _ = updater
    }

    @Test("late async reload cannot overwrite newer configuration")
    func lateAsyncReloadDoesNotOverwriteNewerEdit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "font-size = 14\n".write(to: file, atomically: true, encoding: .utf8)

        let holdNextRead = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let returnedStaleText = Mutex(false)
        let timeout = DispatchTimeInterval.seconds(15 * testTimeoutScale)
        let store = ConfigurationStore(
            fileURL: file,
            readFile: { url in
                if holdNextRead.withLock({
                    let current = $0
                    $0 = false
                    return current
                }) {
                    guard release.wait(timeout: .now() + timeout) == .success else {
                        return .unreadable(ConfigurationStore.TimedOutError())
                    }
                    returnedStaleText.withLock { $0 = true }
                    return .text("font-size = 11\n")
                }
                return UserFile.readText(at: url, maximumBytes: ConfigurationStore.maximumFileBytes)
            },
            fileAccessTimeout: timeout,
            retryDelay: 60)
        // Watch installation starts its own read and shares the two probe slots.
        await waitUntil("configuration watches") { store.fileSource != nil && store.directorySource != nil }
        await store.waitForIdle()
        try #require(store.configuration.fontSize == 14)

        do {
            defer { release.signal() }
            holdNextRead.withLock { $0 = true }
            store.reloadAsync()
            // Only the old async read may consume the gate, never the synchronous reload.
            await waitUntil("old configuration read to start") { !holdNextRead.withLock { $0 } }
            try #require(store.activeAsyncReads == 1)
            try "font-size = 20\n".write(to: file, atomically: true, encoding: .utf8)
            store.reload()
            #expect(store.configuration.fontSize == 20)
        }
        await store.waitForIdle()
        #expect(returnedStaleText.withLock { $0 }, "the old read must return text, not time out")
        #expect(store.configuration.fontSize == 20, "late stale read must be ignored")
    }

    // MARK: - UPG-03: Written config must be re-readable

    private func paddedConfig(targetBytes: Int, suffix: String = "") -> String {
        let base = Configuration().serialized()
        let key = "future-pad = "
        let needed = targetBytes - base.utf8.count - suffix.utf8.count - key.utf8.count - 1
        precondition(needed >= 0, "base config already exceeds targetBytes")
        return base + key + String(repeating: "a", count: needed) + "\n" + suffix
    }

    @Test("serialized write exceeding maximumFileBytes is rejected without touching disk")
    func writeRejectsOversizedSerializedConfig() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let exact = fullConfiguration()
        #expect(exact.utf8.count == ConfigurationStore.maximumFileBytes)
        let exactData = Data(exact.utf8)
        try exactData.write(to: file)

        let store = ConfigurationStore(fileURL: file)
        #expect(store.readError == nil)

        // "audible" is 1 byte longer than "visual" -> exactly maximumFileBytes + 1.
        let oversizedSaved = store.update { config in
            config.bell = .audible
        }
        #expect(!oversizedSaved, "writing beyond 1 MiB must be refused before replacing the file")
        #expect(store.readError == nil, "existing on-disk file stays readable")
        #expect(store.lastWriteError is ConfigurationStore.WriteTooLargeError)
        #expect(try Data(contentsOf: file) == exactData, "existing file must stay byte-for-byte identical")

        // "muted" is 1 byte shorter than "visual" -> maximumFileBytes - 1, succeeds.
        let smallerSaved = store.update { config in
            config.bell = .muted
        }
        #expect(smallerSaved)
        #expect(store.lastWriteError == nil)
        let reread = ConfigurationStore(fileURL: file)
        #expect(reread.readError == nil)
        #expect(reread.configuration.bell == .muted)
    }

    @Test("replaceForImport sets lastWriteError when oversized")
    func replaceForImportReportsOversizedError() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let initial = "font-size = 14\n"
        try initial.write(to: file, atomically: true, encoding: .utf8)

        let store = ConfigurationStore(fileURL: file)
        let oversized = paddedConfig(targetBytes: ConfigurationStore.maximumFileBytes + 1)
        #expect(oversized.utf8.count == ConfigurationStore.maximumFileBytes + 1)
        let replaced = store.replaceForImport(oversized, expecting: initial)
        #expect(!replaced)
        #expect(store.lastWriteError is ConfigurationStore.WriteTooLargeError)
        #expect(try String(contentsOf: file, encoding: .utf8) == initial)
    }

    @Test("UserFile.readText honors exact limit-1, limit, and limit+1 UTF-8 boundaries")
    func userFileReadBoundaries() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let limit = 128
        for delta in [-1, 0, 1] {
            let file = dir.appendingPathComponent("cfg-\(delta)")
            let prefix = "字"
            let text = prefix + String(repeating: "x", count: limit + delta - prefix.utf8.count)
            #expect(text.utf8.count == limit + delta)
            try Data(text.utf8).write(to: file)
            let read = UserFile.readText(at: file, maximumBytes: limit)
            if delta <= 0 {
                if case .text(let got) = read {
                    #expect(got == text)
                } else {
                    Issue.record("expected .text for delta \(delta)")
                }
            } else {
                if case .unreadable(let error) = read {
                    #expect(error is UserFile.TooLargeError)
                } else {
                    Issue.record("expected TooLargeError for delta \(delta)")
                }
            }
        }
    }

    @Test("UserFile.write enforces maximumBytes without creating a file")
    func userFileWriteRejectsOversizedBeforeTouchingDisk() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        #expect(throws: UserFile.TooLargeError.self) {
            try UserFile.write("abcdef", to: file, maximumBytes: 5)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try UserFile.write("abcde", to: file, maximumBytes: 5)
        #expect(try String(contentsOf: file, encoding: .utf8) == "abcde")
    }
}

extension ConfigurationUpgradeReliabilityTests {
    private func fullConfiguration() -> String {
        let probe = Configuration().serialized(preserving: [("future-note", "")])
        let remaining = ConfigurationStore.maximumFileBytes - probe.utf8.count
        return Configuration().serialized(
            preserving: [("future-note", String(repeating: "a", count: remaining))])
    }

    @Test("Retry preserves an oversized queued edit until the file has room")
    func retryOversizedQueuedEdit() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let exact = fullConfiguration()
        try Data(exact.utf8).write(to: file)
        let store = ConfigurationStore(fileURL: file)
        store.enqueueUpdate { $0.bell = .audible }
        await store.waitForIdle()
        #expect(store.lastWriteError is ConfigurationStore.WriteTooLargeError)
        try #require(store.hasPendingEdits)
        #expect(try Data(contentsOf: file) == Data(exact.utf8))

        try Data(Configuration().serialized().utf8).write(to: file, options: .atomic)
        #expect(store.retryPendingEdits())
        await store.waitForIdle()
        #expect(!store.hasPendingEdits && store.lastWriteError == nil)
        #expect(ConfigurationStore(fileURL: file).configuration.bell == .audible)
    }
}
