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
import Darwin
import Foundation

/// Drain both pipes without blocking a cooperative executor or waiting for a
/// descendant process to close an inherited descriptor.
nonisolated enum SimulatorCommand {
    struct Output: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    @concurrent static func run(
        _ executable: String, _ arguments: [String], environment: [String: String]? = nil,
        timeout: Double, timeoutCode: String, input: Data? = nil
    ) async throws -> Output {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        let output = Pipe(), error = Pipe(), stdin = Pipe()
        process.standardOutput = output
        process.standardError = error
        if input != nil { process.standardInput = stdin } else { process.standardInput = FileHandle.nullDevice }
        let out = output.fileHandleForReading.fileDescriptor
        let err = error.fileHandleForReading.fileDescriptor
        guard fcntl(out, F_SETFL, O_NONBLOCK) == 0, fcntl(err, F_SETFL, O_NONBLOCK) == 0 else {
            throw CortaIPCError(code: "EXEC_FAILED", message: "Cannot configure subprocess pipes.")
        }
        try process.run()
        do {
            return try await collect(process, out: out, err: err, stdin: stdin, input: input,
                                     timeout: timeout, timeoutCode: timeoutCode)
        } catch {
            // Reap before releasing the query slot. A cancelled task cannot
            // sleep for a grace period, so wait on a dedicated blocking queue.
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .utility).async {
                    if process.isRunning {
                        process.terminate()
                        for _ in 0..<20 where process.isRunning { usleep(10_000) }
                        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    }
                    process.waitUntilExit()
                    done.resume()
                }
            }
            throw error
        }
    }

    private static func collect(
        _ process: Process, out: Int32, err: Int32, stdin: Pipe, input: Data?, timeout: Double, timeoutCode: String
    ) async throws -> Output {
        if let input {
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
        }
        var stdout = Data(), stderr = Data()
        var bytes = [UInt8](repeating: 0, count: 65536)
        func drain(_ fd: Int32, _ data: inout Data, limit: Int) throws -> Bool {
            var received = false
            while true {
                let count = read(fd, &bytes, 65536)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return received }
                if data.count + count > limit {
                    throw CortaIPCError(code: "OUTPUT_LIMIT", message: "Simulator tool output exceeded the byte limit.")
                }
                data.append(bytes, count: count)
                received = true
            }
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            try Task.checkCancellation()
            let running = process.isRunning
            let readOut = try drain(out, &stdout, limit: 32 * 1024 * 1024)
            let readErr = try drain(err, &stderr, limit: 512 * 1024)
            if !running { break }
            guard ContinuousClock.now < deadline else {
                throw CortaIPCError(code: timeoutCode, message: "Simulator tool timed out.")
            }
            if !readOut && !readErr { try await Task.sleep(for: .milliseconds(8)) }
        }
        return Output(status: process.terminationStatus, stdout: stdout, stderr: stderr)
    }
}
