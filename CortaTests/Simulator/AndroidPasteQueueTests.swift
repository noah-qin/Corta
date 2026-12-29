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

import CortaIPC
import Foundation
import Synchronization
import Testing

@testable import Corta

struct AndroidPasteQueueTests {
    @Test func pasteWaitsForThePreviousKeyOnTheSameEmulator() async throws {
        let queue = AndroidPasteQueue()
        let log = Mutex<[String]>([])
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }

        @Sendable func paste(_ text: String, serial: String) async throws {
            try await queue.paste(text, serial: serial, write: { _, value in
                log.withLock { $0.append("write " + value) }
            }, wait: {}, send: { _, command in
                #expect(command == ["keyevent", "279"])
                if text == "first" {
                    for await _ in gate.stream { break }
                }
                log.withLock { $0.append("paste " + text) }
            }, verify: {})
        }

        let first = Task { try await paste("first", serial: "A") }
        defer { first.cancel() }
        try await waitUntil { log.withLock { $0 == ["write first"] } }
        let second = Task { try await paste("second", serial: "A") }
        defer { second.cancel() }
        try await waitUntil { await queue.pending(for: "A") == 1 }
        let cancelled = Task { try await paste("cancelled", serial: "A") }
        defer { cancelled.cancel() }
        try await waitUntil { await queue.pending(for: "A") == 2 }
        cancelled.cancel()
        try await waitUntil { await queue.pending(for: "A") == 1 }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        try await paste("other", serial: "B")
        #expect(log.withLock { $0 } == ["write first", "write other", "paste other"])
        gate.continuation.finish()
        try await first.value
        try await second.value
        #expect(log.withLock { $0 } == [
            "write first", "write other", "paste other", "paste first", "write second", "paste second",
        ])
    }

    private func waitUntil(_ ready: () async -> Bool) async throws {
        let deadline = SuspendingClock.now + .seconds(3)
        while !(await ready()), SuspendingClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(await ready())
    }

    @Test func aStaleTargetAfterWritingReceivesNoKeyAndReleasesTheQueue() async throws {
        let queue = AndroidPasteQueue()
        let active = Mutex(true)
        let keys = Mutex<[[String]]>([])
        let send: @Sendable (String, [String]) async throws -> Void = { _, args in
            keys.withLock { $0.append(args) }
        }
        await #expect(throws: CancellationError.self) {
            try await queue.paste("first", serial: "A", write: { _, _ in }, wait: {
                active.withLock { $0 = false }
            }, send: send, verify: {
                guard active.withLock({ $0 }) else { throw CancellationError() }
            })
        }
        #expect(keys.withLock { $0.isEmpty })
        try await queue.paste("test value", serial: "A", write: { _, _ in
            throw CocoaError(.fileReadUnknown)
        }, wait: { Issue.record("Waited for a failed clipboard write") }, send: send, verify: {})
        #expect(keys.withLock { $0 } == [["text", "'test%svalue'"]])
    }

    @MainActor @Test func revokedCLIInputStopsBeforeDeviceDiscovery() async {
        let device = CortaIPCDevice(
            udid: "android:" + UUID().uuidString, name: "Test", runtime: "35", state: "Booted", platform: "android")
        var params = CortaIPCParams()
        params.text = "test"
        await #expect(throws: CancellationError.self) {
            _ = try await CortaIPCRouter.execute(.simText, params, device: device, pane: "test",
                                                verifyInput: { throw CancellationError() })
        }
    }
}
