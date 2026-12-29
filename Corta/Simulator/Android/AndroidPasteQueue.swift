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

/// Both sidebar and CLI must own the same emulator's clipboard until its
/// paste key has finished. Suspending an actor alone would allow reentry.
actor AndroidPasteQueue {
    static let shared = AndroidPasteQueue()
    private typealias Waiter = (id: UUID, continuation: CheckedContinuation<Void, Error>)
    private var waiters: [String: [Waiter]] = [:]

    func paste(
        _ text: String, serial: String,
        write: @Sendable (String, String) async throws -> Void = {
            try await AndroidEmulatorInput.shared.setClipboard(serial: $0, text: $1)
        },
        wait: @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(150)) },
        send: @Sendable (String, [String]) async throws -> Void = AndroidEmulatorManager.runADBInput,
        verify: @MainActor @Sendable () throws -> Void
    ) async throws {
        try await acquire(serial)
        defer { release(serial) }
        try Task.checkCancellation()
        try await verify()
        let command: [String]
        do {
            try await write(serial, text)
            command = ["keyevent", "279"]
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard let argument = SimulatorAutomation.androidInputArgument(text) else { throw error }
            command = ["text", argument]
        }
        if command.first == "keyevent" { try await wait() }
        try Task.checkCancellation()
        try await verify()
        try await send(serial, command)
    }

    func pending(for serial: String) -> Int { waiters[serial]?.count ?? 0 }

    private func acquire(_ serial: String) async throws {
        try Task.checkCancellation()
        guard waiters[serial] != nil else {
            waiters[serial] = []
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[serial]?.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancel(id, for: serial) }
        }
    }

    private func cancel(_ id: UUID, for serial: String) {
        guard let index = waiters[serial]?.firstIndex(where: { $0.id == id }) else { return }
        waiters[serial]?.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func release(_ serial: String) {
        if pending(for: serial) == 0 {
            waiters[serial] = nil
        } else {
            waiters[serial]?.removeFirst().continuation.resume()
        }
    }
}
