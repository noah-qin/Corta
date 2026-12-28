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

/// A cancellation belongs to the requesting window. A child process belongs to
/// all its waiters, and still occupies a slot until it has actually exited.
actor SimulatorProbes {
    static let shared = SimulatorProbes()
    typealias Output = SimulatorCommand.Output
    typealias Operation = @Sendable () async throws -> Output

    private struct Flight {
        let token = UUID()
        let run: Operation
        var waiters: [UUID: CheckedContinuation<Output, Error>] = [:]
        var task: Task<Void, Never>?
    }

    private var flights: [String: Flight] = [:]
    private var pending: [String] = []
    private var running = 0

    func request(_ key: String, run: @escaping Operation) async throws -> Output {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                if flights[key] == nil {
                    flights[key] = Flight(run: run)
                    pending.append(key)
                }
                flights[key]?.waiters[id] = waiter
                schedule()
            }
        } onCancel: {
            Task { await self.cancel(key, id: id) }
        }
    }

    private func cancel(_ key: String, id: UUID) {
        guard let waiter = flights[key]?.waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if flights[key]?.waiters.isEmpty == true {
            flights.removeValue(forKey: key)?.task?.cancel()
            pending.removeAll { $0 == key }
        }
    }

    func invalidate(_ key: String) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        pending.removeAll { $0 == key }
        flight.task?.cancel()
        for waiter in flight.waiters.values { waiter.resume(throwing: CancellationError()) }
    }

    private func schedule() {
        while running < 2, !pending.isEmpty {
            let key = pending.removeFirst()
            guard let flight = flights[key] else { continue }
            running += 1
            let operation = flight.run
            let token = flight.token
            flights[key]?.task = Task {
                let result: Result<Output, Error>
                do { result = .success(try await operation()) } catch { result = .failure(error) }
                running -= 1
                if flights[key]?.token == token, let finished = flights.removeValue(forKey: key) {
                    for waiter in finished.waiters.values { waiter.resume(with: result) }
                }
                schedule()
            }
        }
    }
}

/// Serialize cold starts through bootstatus, including starts requested by
/// CLI clients in other windows. Cancellation removes a queued start.
actor SimulatorBootQueue {
    static let shared = SimulatorBootQueue()
    private var occupied = false
    private var queue: [(UUID, CheckedContinuation<Void, Error>)] = []

    func perform<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if occupied {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { queue.append((id, $0)) }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }
        occupied = true
        defer {
            if queue.isEmpty { occupied = false } else { queue.removeFirst().1.resume() }
        }
        try Task.checkCancellation()
        return try await operation()
    }

    private func cancel(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.0 == id }) else { return }
        queue.remove(at: index).1.resume(throwing: CancellationError())
    }
}
