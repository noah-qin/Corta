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
import Testing

@testable import Corta

@MainActor
extension ConfigurationUpgradeReliabilityTests {
    // MARK: - B08: Slow file ops, ordering, symlinks, conflicts, cancel & retry

    @Test("enqueueUpdate does not block MainActor and executes overlapping saves in FIFO order")
    func enqueueUpdateIsNonBlockingAndOrdered() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-cfg-b08-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)

        let releaseFirst = Mutex(false)
        let writeCount = Mutex(0)
        let store = ConfigurationStore(
            fileURL: file,
            writeFile: { text, url, maxBytes, exclusive, shouldCommit in
                let index = writeCount.withLock {
                    $0 += 1
                    return $0
                }
                if index == 1 {
                    while !releaseFirst.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
                }
                try UserFile.write(
                    text, to: url, maximumBytes: maxBytes,
                    exclusiveCreate: exclusive, shouldCommit: shouldCommit)
            },
            fileAccessTimeout: .seconds(2),
            retryDelay: 60)

        let started = SuspendingClock.now
        store.enqueueUpdate { $0.fontSize = 18 }
        store.enqueueUpdate { $0.rows = 40 }
        store.enqueueUpdate { $0.fontSize = 22 }
        #expect(SuspendingClock.now - started < .milliseconds(200))

        releaseFirst.withLock { $0 = true }
        await store.waitForIdle()
        #expect(store.configuration.fontSize == 22)
        #expect(store.configuration.rows == 40)
        let reloaded = ConfigurationStore(fileURL: file)
        #expect(reloaded.configuration.fontSize == 22)
        #expect(reloaded.configuration.rows == 40)
    }

    @Test("concurrent save preserves symlink, permissions, and non-conflicting external addition")
    func concurrentSavePreservesSymlinkModeAndExternalAddition() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-cfg-b08-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let realTarget = dir.appendingPathComponent("real-config")
        let link = dir.appendingPathComponent("config")
        try "font-size = 12\nbell = visual\n".write(to: realTarget, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: realTarget.path)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realTarget)

        let injectedExternal = Mutex(false)
        let store = ConfigurationStore(
            fileURL: link,
            writeFile: { text, url, maxBytes, exclusive, shouldCommit in
                if injectedExternal.withLock({
                    let first = !$0
                    $0 = true
                    return first
                }) {
                    try "font-size = 12\nbell = muted\nfuture-ext = kept\n".write(
                        to: realTarget, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: realTarget.path)
                }
                try UserFile.write(
                    text, to: url, maximumBytes: maxBytes,
                    exclusiveCreate: exclusive, shouldCommit: shouldCommit)
            },
            fileAccessTimeout: .seconds(2),
            retryDelay: 60)

        store.enqueueUpdate { $0.fontSize = 18 }
        await store.waitForIdle()

        let attrs = try FileManager.default.attributesOfItem(atPath: link.path)
        #expect(attrs[.type] as? FileAttributeType == .typeSymbolicLink)
        let targetAttrs = try FileManager.default.attributesOfItem(atPath: realTarget.path)
        #expect((targetAttrs[.posixPermissions] as? Int).map { $0 & 0o777 } == 0o640)
        let disk = try String(contentsOf: realTarget, encoding: .utf8)
        #expect(disk.contains("font-size = 18"))
        #expect(disk.contains("bell = muted"))
        #expect(disk.contains("future-ext = kept"))
    }

    @Test("conflicting external edit preserves pending edits and supports cancel and retry")
    func externalConflictPreservesPendingEditsForCancelAndRetry() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-cfg-b08-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "font-size = 12\n".write(to: file, atomically: true, encoding: .utf8)

        let injectConflict = Mutex(true)
        let store = ConfigurationStore(
            fileURL: file,
            writeFile: { text, url, maxBytes, exclusive, shouldCommit in
                if injectConflict.withLock({
                    let active = $0
                    $0 = false
                    return active
                }) {
                    try "font-size = 20\n".write(to: url, atomically: true, encoding: .utf8)
                }
                try UserFile.write(
                    text, to: url, maximumBytes: maxBytes,
                    exclusiveCreate: exclusive, shouldCommit: shouldCommit)
            },
            fileAccessTimeout: .seconds(2),
            retryDelay: 60)

        #expect(!store.update { $0.fontSize = 18 })
        #expect(store.hasConflict)
        #expect(store.hasPendingEdits)
        #expect(store.lastWriteError is ConfigurationStore.ExternalConflictError)
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 20\n")

        let model = SettingsModel(store: store)
        #expect(model.saveStatus.kind == .failed)
        #expect(model.saveStatus.secondaryActionTitle == L10n.text("common.cancel"))
        #expect(model.saveStatus.message == L10n.text("settings.status.configConflict"))
        let quitMessage = await store.unsavedSettingsReason(until: .now())
        #expect(quitMessage == model.saveStatus.message)
        model.retryWrite()
        await store.waitForIdle()
        #expect(!store.hasConflict)
        #expect(!store.hasPendingEdits)
        #expect(store.configuration.fontSize == 18)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("font-size = 18"))

        injectConflict.withLock { $0 = true }
        #expect(!store.update { $0.fontSize = 15 })
        #expect(store.hasConflict)
        model.cancelPendingWrite()
        await store.waitForIdle()
        #expect(!store.hasConflict)
        #expect(!store.hasPendingEdits)
        #expect(store.lastWriteError == nil)
        #expect(store.configuration.fontSize == 20)
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 20\n")
    }

    @Test("A slow settings save releases the main actor and acknowledges the write only after commit")
    func settingsSaveIsNonBlocking() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\n".write(to: file, atomically: true, encoding: .utf8)
        let gate = DispatchSemaphore(value: 0)
        let blocked = Mutex(false)
        let store = ConfigurationStore(fileURL: file, writeFile: { text, url, max, exclusive, check in
            if gate.wait(timeout: .now() + .seconds(2)) == .timedOut { blocked.withLock { $0 = true } }
            try UserFile.write(text, to: url, maximumBytes: max, exclusiveCreate: exclusive, shouldCommit: check)
        }, fileAccessTimeout: .seconds(3))
        let model = SettingsModel(store: store)
        model.setFontSize(19)
        #expect(model.saveStatus.kind != .saved)
        #expect(store.configuration.fontSize == 12)
        gate.signal()
        await model.waitForPendingEdits()
        let didBlock = blocked.withLock { $0 }
        #expect(!didBlock)
        #expect(model.saveStatus.kind == .saved)
        #expect(ConfigurationStore(fileURL: file).configuration.fontSize == 19)
    }

    @Test("Another edit after a failed save retains both edits for explicit retry")
    func retryAfterSecondEdit() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let first = Mutex(true)
        let store = ConfigurationStore(fileURL: file, writeFile: { text, url, max, exclusive, check in
            if first.withLock({ flag in defer { flag = false }; return flag }) { throw POSIXError(.ENOSPC) }
            try UserFile.write(text, to: url, maximumBytes: max, exclusiveCreate: exclusive, shouldCommit: check)
        })
        let model = SettingsModel(store: store)
        model.setFontSize(19)
        await model.waitForPendingEdits()
        try #require(store.hasPendingEdits)
        #expect(model.saveStatus.kind == .failed)
        model.setRows(40)
        await model.waitForPendingEdits()
        #expect(store.hasPendingEdits)
        #expect(store.configuration.fontSize == 12)
        model.retryWrite()
        await model.waitForPendingEdits()
        let reloaded = ConfigurationStore(fileURL: file)
        #expect(reloaded.configuration.fontSize == 19)
        #expect(reloaded.configuration.rows == 40)
        #expect(!store.hasPendingEdits)
    }

    @Test("Quit waits for both queued settings edits even without a workspace")
    func quitDrainsSettings() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file)
        let app = AppDelegate()
        app.layoutPersistenceSuspended = true
        store.enqueueUpdate { $0.fontSize = 19 }
        store.enqueueUpdate { $0.rows = 42 }
        var reply: Bool?
        // This case checks that both edits drain. Give the quit task the same
        // CI scheduling budget as waitUntil, including time off the main actor.
        let timeout = DispatchTimeInterval.seconds(15 * testTimeoutScale)
        let response = app.beginTerminationSave(timeout: timeout, configuration: store, confirmSettingsFailure: {
            Issue.record("Unexpected settings save failure: \($0)")
            return false
        }, reply: { reply = $0 })
        #expect(response == .terminateLater)
        #expect(reply == nil)
        await waitUntil("quit after both settings edits") { reply != nil }
        #expect(reply == true)
        #expect(!store.hasPendingEdits)
        let saved = ConfigurationStore(fileURL: file)
        #expect(saved.configuration.fontSize == 19)
        #expect(saved.configuration.rows == 42)
    }

    @Test("A settings write failure can cancel quit and leaves the edit available to retry")
    func cancelQuitWithPendingSettings() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file, writeFile: { _, _, _, _, _ in throw POSIXError(.ENOSPC) })
        let app = AppDelegate()
        app.layoutPersistenceSuspended = true
        store.enqueueUpdate { $0.fontSize = 19 }
        let reason = await store.unsavedSettingsReason(until: .now())
        #expect(reason == L10n.format("settings.status.writeFailed", L10n.text("settings.status.configTimedOut")))
        await store.waitForIdle()
        var replies: [Bool] = []
        var reasons: [String] = []
        let response = app.beginTerminationSave(configuration: store, confirmSettingsFailure: { detail in
            reasons.append(detail)
            return false
        }, reply: { replies.append($0) })
        #expect(response == .terminateLater)
        await waitUntil("quit cancelled after settings failure") { !replies.isEmpty }
        let detail = L10n.format("settings.status.writeOutOfSpace", file.path)
        #expect(reasons == [L10n.format("settings.status.writeFailed", detail)])
        #expect(replies == [false])
        #expect(!app.isTerminating)
        #expect(!app.isAskingToTerminate)
        #expect(app.workspaces.autoSaveSuspensionCount == 0)
        #expect(store.hasPendingEdits)
        #expect(try String(contentsOf: file, encoding: .utf8) == "font-size = 12\n")
    }

    @Test("Cancelling an in-flight edit cannot consume a later queued edit")
    func cancelBeforeReadCompletes() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file)
        store.enqueueUpdate { $0.fontSize = 19 }
        store.cancelPendingEdits()
        // Queue the replacement before either the stale read or the reload
        // can deliver its completion on the main actor.
        store.enqueueUpdate { $0.rows = 42 }
        await store.waitForIdle()
        let reloaded = ConfigurationStore(fileURL: file)
        #expect(reloaded.configuration.fontSize == 12)
        #expect(reloaded.configuration.rows == 42)
        #expect(!store.hasPendingEdits)
    }

    @Test("An exhausted file budget keeps the edit for retry without writing")
    func queuedSaveTimesOutWithNoSlot() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "rows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(
            fileURL: file, fileAccessTimeout: .milliseconds(500 * testTimeoutScale), retryDelay: 60)
        await waitUntil("configuration watches") { store.fileSource != nil && store.directorySource != nil }
        await store.waitForIdle()
        do {
            try #require(store.accessBudget.take())
            defer { store.accessBudget.give() }
            try #require(store.accessBudget.take())
            defer { store.accessBudget.give() }
            store.enqueueUpdate { $0.rows = 42 }
            await store.waitForIdle()
            #expect(store.readError is ConfigurationStore.TimedOutError)
            #expect(store.hasPendingEdits)
            #expect(try String(contentsOf: file, encoding: .utf8) == "rows = 24\n")
        }
        try #require(store.retryPendingEdits())
        await store.waitForIdle()
        #expect(!store.hasPendingEdits)
        #expect(ConfigurationStore(fileURL: file).configuration.rows == 42)
    }

    @Test("A replacement save survives both file slots being occupied by cancelled work")
    func replacementWaitsForFileAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let gate = DispatchSemaphore(value: 0)
        let heldReads = Mutex<Int?>(nil)
        let timeout = DispatchTimeInterval.seconds(5 * testTimeoutScale)
        let store = ConfigurationStore(fileURL: file, readFile: { url in
            let hold = heldReads.withLock { count in
                guard let current = count, current < 2 else { return false }
                count = current + 1
                return true
            }
            if hold, gate.wait(timeout: .now() + timeout) == .timedOut {
                Issue.record("The test did not release the configuration read")
            }
            return UserFile.readText(at: url, maximumBytes: ConfigurationStore.maximumFileBytes)
        }, fileAccessTimeout: timeout)
        await waitUntil("configuration watches") { store.fileSource != nil && store.directorySource != nil }
        await store.waitForIdle()
        heldReads.withLock { $0 = 0 }
        store.enqueueUpdate { $0.fontSize = 19 }
        await waitUntil("original read") { heldReads.withLock { $0 == 1 } }
        store.cancelPendingEdits()
        await waitUntil("cancellation reload") { heldReads.withLock { $0 == 2 } }
        store.enqueueUpdate { $0.rows = 42 }
        // Simulate two slow reads. Only waitForIdle determines when the save finished.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) {
            gate.signal()
            gate.signal()
        }
        await store.waitForIdle()
        #expect(store.readError == nil)
        #expect(!store.hasPendingEdits)
        let reloaded = ConfigurationStore(fileURL: file)
        #expect(reloaded.configuration.fontSize == 12)
        #expect(reloaded.configuration.rows == 42)
    }
}
