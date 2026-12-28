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

import Darwin
import Foundation

/// Only read-only requests may reuse a process. Stdin EOF also closes the
/// helper when the host exits. Neither input text nor screen content is logged.
actor SimulatorAccessibilityPool {
    static let shared = SimulatorAccessibilityPool()

    private struct Worker {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        var remaining = 16
        var expiry: Task<Void, Never>?

        func stop() {
            expiry?.cancel()
            try? input.close()
            if process.isRunning { process.terminate() }
        }
    }

    private var idle: [String: Worker] = [:]
    private var active: Set<String> = []

    private func launch(_ helper: URL, udid: String, display: UInt32) throws -> Worker {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = helper
        process.arguments = [udid, SimulatorHIDBridge.resolveDeveloperDirectory(), "serve", String(display)]
        process.environment = SimulatorAutomation.helperEnvironment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
              fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(.EIO)
        }
        try process.run()
        return Worker(process: process, input: input.fileHandleForWriting, output: output.fileHandleForReading)
    }

    func read(_ helper: URL, udid: String, display: UInt32) async throws -> Data {
        let key = "\(udid)/\(display)"
        let until = ContinuousClock.now + .seconds(10)
        while active.contains(key) || active.count >= 4 {
            guard ContinuousClock.now < until else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(8))
        }
        try Task.checkCancellation()
        active.insert(key)
        defer { active.remove(key) }
        var worker = try idle.removeValue(forKey: key) ?? launch(helper, udid: udid, display: display)
        worker.expiry?.cancel()
        do {
            try worker.input.write(contentsOf: Data("inspect\n".utf8))
            var response = Data()
            var buffer = [UInt8](repeating: 0, count: 32_768)
            while ContinuousClock.now < until {
                try Task.checkCancellation()
                let count = Darwin.read(worker.output.fileDescriptor, &buffer, buffer.count)
                if count < 0 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(3))
                    continue
                }
                guard count > 0, response.count + count <= 2_097_153 else { throw POSIXError(.EIO) }
                response.append(contentsOf: buffer.prefix(count))
                guard response.last == 10 else { continue }
                response.removeLast()
                worker.remaining -= 1
                if worker.remaining > 0, idle.count < 4 {
                    worker.expiry = Task {
                        do { try await Task.sleep(for: .seconds(20)) } catch { return }
                        guard !Task.isCancelled else { return }
                        idle.removeValue(forKey: key)?.stop()
                    }
                    idle[key] = worker
                } else {
                    worker.stop()
                }
                return response
            }
            throw POSIXError(.ETIMEDOUT)
        } catch {
            worker.stop()
            throw error
        }
    }
}
