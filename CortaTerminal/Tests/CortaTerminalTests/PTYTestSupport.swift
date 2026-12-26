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

import CortaPOSIX
import Foundation
import Darwin
import Testing

@testable import CortaTerminal

/// Test helpers. Everything here drives a *real* pty and a *real* child
/// process: the whole point is that the system calls are right, and a
/// mock would only assert that our mock matches our beliefs.
enum PTYFixture {
    /// `/bin/sh -c script`, on a pty of the given size.
    static func shell(
        _ script: String,
        size: TerminalSize = TerminalSize(),
        terminationHandler: (@Sendable (ProcessExit) -> Void)? = nil
    ) throws -> PTY {
        try PTY.spawn(
            executable: "/bin/sh",
            arguments: ["-c", script],
            size: size,
            terminationHandler: terminationHandler
        )
    }

    /// A null buffer reports space to reserve, including unused slots. Only
    /// the filled buffer's byte count describes the live descriptors.
    static func openDescriptorCount() throws -> Int {
        let capacity = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        try #require(capacity > 0)
        let bytes = withUnsafeTemporaryAllocation(
            byteCount: Int(capacity), alignment: MemoryLayout<proc_fdinfo>.alignment
        ) {
            proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, $0.baseAddress, capacity)
        }
        let stride = MemoryLayout<proc_fdinfo>.stride
        try #require(bytes > 0 && bytes < capacity && Int(bytes).isMultiple(of: stride),
            "failed or truncated descriptor list (\(bytes) bytes in a \(capacity)-byte buffer)")
        return Int(bytes) / stride
    }
}

extension PTY {
    /// Reads until `isSatisfied` accepts the accumulated output, the child
    /// closes the pty, or `timeout` elapses.
    ///
    /// Uses `poll` so a wedged child fails the test instead of hanging it.
    func readOutput(
        timeout: Duration = .seconds(10),
        until isSatisfied: (String) -> Bool = { _ in false }
    ) -> String {
        var accumulated = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = SuspendingClock.now + timeout

        while SuspendingClock.now < deadline {
            let remaining = SuspendingClock.now.duration(to: deadline)
            let milliseconds = Int32(
                clamping: remaining.components.seconds * 1000
                    + remaining.components.attoseconds / 1_000_000_000_000_000
            )
            var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, max(milliseconds, 1))
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { break }  // timed out

            let count = buffer.withUnsafeMutableBytes { bytes in
                (try? read(into: bytes)) ?? 0
            }
            if count == 0 { break }  // end of file
            accumulated.append(contentsOf: buffer[0..<count])
            if isSatisfied(String(decoding: accumulated, as: UTF8.self)) { break }
        }
        return String(decoding: accumulated, as: UTF8.self)
    }

    /// Reads until the output contains `needle`, or the timeout expires.
    func readOutput(containing needle: String, timeout: Duration = .seconds(10)) -> String {
        readOutput(timeout: timeout) { $0.contains(needle) }
    }

    /// Writes `text` to the child's terminal.
    func write(text: String) throws {
        let bytes = Array(text.utf8)
        _ = try bytes.withUnsafeBytes { try writeAll($0) }
    }
}

/// The whitespace-separated fields of `text`, for parsing command output.
func fields(of text: String) -> [String] {
    text.split(whereSeparator: \Character.isWhitespace)
        .map(String.init)
}

/// A ceiling, scaled for the environment the tests are running in.
///
/// The ceilings here exist to stop a wedged child hanging the run, and are
/// deliberately generous so that reaching one means something is genuinely
/// wrong rather than that the machine was busy. Under a sanitizer that stops
/// being true: thread sanitizer instrumentation costs roughly an order of
/// magnitude, and `catOfALargeFileDoesNotStallTheChild` reached its 30-second
/// ceiling on a run that found no data race at all. The nightly sanitizer
/// lane sets `CORTA_TEST_TIMEOUT_SCALE`; nothing else does, so every other
/// run keeps the original number.
func testTimeout(_ seconds: Int) -> Duration {
    .seconds(seconds * testTimeoutScale)
}

/// The same ceiling as a `TimeInterval`, for the waits that are expressed
/// in `Date` arithmetic.
func testTimeoutInterval(_ seconds: TimeInterval) -> TimeInterval {
    seconds * TimeInterval(testTimeoutScale)
}

/// `CORTA_TEST_TIMEOUT_SCALE`, or 1 when unset or not a positive integer.
/// Whether this test process runs under the thread or address sanitizer
/// (the nightly lane), found by the runtime it loaded: a test whose point is
/// a workload's shape, not its size, can shrink the workload there.
let isRunningUnderSanitizer: Bool = (0..<_dyld_image_count()).contains { index in
    guard let name = _dyld_get_image_name(index) else { return false }
    let image = String(cString: name)
    return image.contains("clang_rt.tsan") || image.contains("clang_rt.asan")
}

var testTimeoutScale: Int {
    let scale = ProcessInfo.processInfo.environment["CORTA_TEST_TIMEOUT_SCALE"]
        .flatMap(Int.init) ?? 1
    return max(1, scale)
}
