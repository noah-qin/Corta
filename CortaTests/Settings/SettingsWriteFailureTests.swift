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
struct SettingsWriteFailureTests {
    @Test("Write failures use domain and code, including a wrapped file system cause")
    func reasons() {
        let path = "/fixture/config"
        func reason(_ error: Error?) -> String {
            ConfigurationStore.writeFailureReason(error, path: path)
        }

        let permission = L10n.format("settings.status.writePermissionDenied", path)
        #expect(reason(POSIXError(.EACCES)) == permission)
        #expect(reason(POSIXError(.EPERM)) == permission)
        #expect(reason(CocoaError(.fileWriteNoPermission)) == permission)
        let space = L10n.format("settings.status.writeOutOfSpace", path)
        #expect(reason(POSIXError(.ENOSPC)) == space)
        #expect(reason(CocoaError(.fileWriteOutOfSpace)) == space)
        let wrapped = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        #expect(reason(wrapped) == space)
        let timeout = L10n.text("settings.status.configTimedOut")
        #expect(reason(POSIXError(.ETIMEDOUT)) == timeout)
        #expect(reason(ConfigurationStore.TimedOutError()) == timeout)
        let unrelated = NSError(domain: "Fixture", code: Int(EACCES), userInfo: [
            NSLocalizedDescriptionKey: "Permission denied",
        ])
        #expect(reason(unrelated) == L10n.format("settings.status.writeErrorDetail", "Fixture \(EACCES)"))
        #expect(reason(nil) == L10n.text("settings.status.writeFailedUnknown"))
        let readError = ConfigurationStore.PermissionDeniedError(path: path)
        #expect(reason(readError) == L10n.format("settings.status.configPermissionDenied", path))
    }

    @Test("A successful reload keeps Retry and Cancel available for a stopped queue")
    func readRecoveryKeepsPendingEdit() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = ConfigurationStore(fileURL: file)
        try Data([0xff]).write(to: file)
        store.enqueueUpdate { $0.bestFitSplit = true }
        await store.waitForIdle()
        try #require(store.readError != nil && store.hasPendingEdits)

        let original = "best-fit-split = false\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        store.reloadAsync()
        await store.waitForIdle()
        #expect(store.readError == nil && store.lastWriteError != nil)
        let model = SettingsModel(store: store)
        #expect(model.saveStatus.actionTitle == L10n.text("settings.status.retry"))
        #expect(model.saveStatus.secondaryActionTitle == L10n.text("common.cancel"))
        model.cancelPendingWrite()
        await store.waitForIdle()
        #expect(!store.hasPendingEdits && store.lastWriteError == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test("The split setting stays queued after a denied save and a cancelled quit")
    func permissionDeniedThenRetry() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = "best-fit-split = false\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let writes = Mutex(0)
        let store = ConfigurationStore(fileURL: file, writeFile: { text, url, maxBytes, exclusive, check in
            let count = writes.withLock { $0 += 1; return $0 }
            if count == 1 {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.EACCES)])
            }
            try UserFile.write(text, to: url, maximumBytes: maxBytes, exclusiveCreate: exclusive, shouldCommit: check)
        })
        let model = SettingsModel(store: store)
        model.set(\.bestFitSplit, true)
        await model.waitForPendingEdits()
        let reason = L10n.format("settings.status.writePermissionDenied", file.path)
        #expect(model.saveStatus.message == L10n.format("settings.status.writeFailed", reason))
        #expect(model.saveStatus.kind == .failed)
        #expect(model.saveStatus.actionTitle == L10n.text("settings.status.retry"))
        #expect(model.saveStatus.secondaryActionTitle == L10n.text("common.cancel"))

        let app = AppDelegate()
        app.layoutPersistenceSuspended = true
        var messages: [String] = []
        var reply: Bool?
        let response = app.beginTerminationSave(configuration: store, confirmSettingsFailure: {
            messages.append($0)
            return false
        }, reply: { reply = $0 })
        #expect(response == .terminateLater)
        await waitUntil("quit cancelled after permission failure") { reply != nil }
        #expect(reply == false)
        #expect(messages == [model.saveStatus.message])
        #expect(store.hasPendingEdits)
        #expect(!store.configuration.bestFitSplit)
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        #expect(writes.withLock { $0 } == 1)

        model.retryWrite()
        await model.waitForPendingEdits()
        #expect(!store.hasPendingEdits)
        #expect(writes.withLock { $0 } == 2)
        #expect(ConfigurationStore(fileURL: file).configuration.bestFitSplit)
    }

    @Test(arguments: [false, true])
    func retryOnlyAcceptsReviewedConflict(sameKeyChangedAgain: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file)
        try "font-size = 20\nrows = 24\n".write(to: file, atomically: true, encoding: .utf8)
        store.enqueueUpdate { $0.fontSize = 18 }
        store.enqueueUpdate { $0.bestFitSplit = true }
        let ids = store.pendingMutations.map(\.id)
        await store.waitForIdle()
        try #require(store.hasConflict)
        #expect(store.configuration.fontSize == 20)
        #expect(store.pendingMutations.map(\.id) == ids)

        // Change the file and retry in one actor turn, before a watcher can reload it.
        let latest = "font-size = \(sameKeyChangedAgain ? 22 : 20)\nrows = 48\nfuture-ext = kept\n"
        try latest.write(to: file, atomically: true, encoding: .utf8)
        try #require(store.retryPendingEdits())
        await store.waitForIdle()
        if sameKeyChangedAgain {
            #expect(store.lastWriteError is ConfigurationStore.ExternalConflictError)
            #expect(store.hasConflict)
            #expect(store.pendingMutations.map(\.id) == ids)
            #expect(try Data(contentsOf: file) == Data(latest.utf8))
            let final = latest + "future-after-retry = untouched\n"
            try final.write(to: file, atomically: true, encoding: .utf8)
            store.cancelPendingEdits()
            await store.waitForIdle()
            #expect(try Data(contentsOf: file) == Data(final.utf8))
            #expect(store.syncedText == final)
            #expect(store.configuration.fontSize == 22)
            #expect(!store.configuration.bestFitSplit)
        } else {
            let disk = try String(contentsOf: file, encoding: .utf8)
            let parsed = Configuration.parse(disk).configuration
            #expect(parsed.fontSize == 18)
            #expect(parsed.bestFitSplit)
            #expect(parsed.rows == 48)
            #expect(disk.components(separatedBy: "future-ext = kept").count == 2)
        }
        #expect(store.configuration.rows == 48)
        #expect(!store.hasPendingEdits)
        #expect(!store.hasConflict)
        #expect(store.lastWriteError == nil)
    }

    @Test(arguments: [1, 2])
    func retryCommitsOnlyUnfinishedEdits(failedAttempt: Int) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = "font-size = 12\nrows = 24\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let attempts = Mutex(0)
        let commits = Mutex<[String]>([])
        let store = ConfigurationStore(fileURL: file, writeFile: { text, url, maxBytes, exclusive, check in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == failedAttempt { throw POSIXError(.ENOSPC) }
            try UserFile.write(text, to: url, maximumBytes: maxBytes, exclusiveCreate: exclusive, shouldCommit: check)
            commits.withLock { $0.append(text) }
        })
        store.enqueueUpdate { $0.fontSize += 1 }
        store.enqueueUpdate { $0.rows += 1 }
        let ids = store.pendingMutations.map(\.id)
        await store.waitForIdle()
        try #require(store.hasPendingEdits)
        #expect(store.pendingMutations.map(\.id) == Array(ids.dropFirst(failedAttempt - 1)))
        #expect(commits.withLock { $0.count } == failedAttempt - 1)
        let beforeRetry = commits.withLock { $0.last } ?? original
        #expect(try String(contentsOf: file, encoding: .utf8) == beforeRetry)

        try #require(store.retryPendingEdits())
        await store.waitForIdle()
        let texts = commits.withLock { $0 }
        #expect(attempts.withLock { $0 } == 3)
        #expect(texts.map { Configuration.parse($0).configuration.fontSize } == [13, 13])
        #expect(texts.map { Configuration.parse($0).configuration.rows } == [24, 25])
        #expect(try String(contentsOf: file, encoding: .utf8) == texts.last)
        #expect(!store.hasPendingEdits)
        #expect(store.lastWriteError == nil)
    }

    @Test(arguments: [18, 21])
    func failedSaveRechecksExternalValueOnRetry(_ externalSize: Int) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "font-size = 12\n".write(to: file, atomically: true, encoding: .utf8)
        let attempts = Mutex(0)
        let store = ConfigurationStore(fileURL: file, writeFile: { text, url, maxBytes, exclusive, check in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == 1 { throw POSIXError(.EACCES) }
            try UserFile.write(text, to: url, maximumBytes: maxBytes, exclusiveCreate: exclusive, shouldCommit: check)
        })
        store.enqueueUpdate { $0.fontSize = 18 }
        await store.waitForIdle()
        let id = try #require(store.pendingMutations.first?.id)
        try #require(store.lastWriteError != nil && !store.hasConflict)

        // A recovered writer must neither normalize an already satisfied edit
        // nor silently overwrite an external value that disagrees with it.
        let latest = "# external edit\nfont-size = \(externalSize)\nfuture-ext = keep\n"
        try latest.write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.pendingMutations.first?.id == id)
        try #require(store.retryPendingEdits())
        await store.waitForIdle()
        #expect(attempts.withLock { $0 } == 1)
        #expect(try Data(contentsOf: file) == Data(latest.utf8))
        #expect(store.configuration.fontSize == Double(externalSize))
        if externalSize == 18 {
            #expect(!store.hasPendingEdits)
            #expect(store.lastWriteError == nil)
        } else {
            #expect(store.hasConflict)
            #expect(store.pendingMutations.first?.id == id)
            store.cancelPendingEdits()
            await store.waitForIdle()
            #expect(try Data(contentsOf: file) == Data(latest.utf8))
        }
    }
}
