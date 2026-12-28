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
import Dispatch
import Synchronization
import Testing

@testable import CortaTerminal

@Suite("TerminalSession resize reliability", .serialized)
struct TerminalSessionResizingReliabilityTests {
    @Test("resize failure keeps grid and PTY at old size without busy-retry or onOutput")
    func resizeFailurePreservesConsistencyAndRetriesSameSize() throws {
        let failNext = Mutex(true)
        let attempts = Mutex(0)
        var seams = TerminalSession.Seams()
        seams.resizeSink = { size, apply throws(PTYError) in
            attempts.withLock { $0 += 1 }
            if failNext.withLock({ $0 }) {
                throw .resizeFailed(code: EIO)
            }
            try apply(size)
        }
        let session = try TerminalSession(
            executable: "/bin/sh",
            arguments: ["-c", "stty size; read -r _; stty size; exit 0"],
            size: TerminalSize(rows: 24, columns: 80),
            seams: seams)
        let outputCalls = Mutex(0)
        session.onOutput = { outputCalls.withLock { $0 += 1 } }
        session.start()
        defer { session.stop() }

        let beforeCalls = outputCalls.withLock { $0 }
        let target = TerminalSize(rows: 40, columns: 100)
        session.resize(to: target)
        session.waitForPendingResizes()

        #expect(attempts.withLock { $0 } == 1, "must not busy-retry on real ioctl error")
        let snapAfterFail = session.snapshot()
        #expect(snapAfterFail.rows == 24 && snapAfterFail.columns == 80)
        #expect(try session.pty.size() == TerminalSize(rows: 24, columns: 80))
        #expect(outputCalls.withLock { $0 } == beforeCalls)

        // Retrying the exact same size once ioctl succeeds updates grid and PTY together.
        failNext.withLock { $0 = false }
        session.resize(to: target)
        session.waitForPendingResizes()

        let snapAfterRetry = session.snapshot()
        #expect(snapAfterRetry.rows == 40 && snapAfterRetry.columns == 100)
        #expect(try session.pty.size() == target)
        #expect(outputCalls.withLock { $0 } > beforeCalls)
        try session.pty.write(text: "\n")
    }

    @Test("rapid consecutive resizes coalesce and late failure after success keeps prior size")
    func rapidResizesCoalesceAndLateFailureKeepsPriorSize() throws {
        let holdWork = DispatchSemaphore(value: 0)
        let enteredWork = DispatchSemaphore(value: 0)
        let holdOnce = Mutex(true)
        let seenSizes = Mutex<[TerminalSize]>([])
        let failSize = Mutex<TerminalSize?>(nil)
        var seams = TerminalSession.Seams()
        seams.resizeWorkGate = {
            if holdOnce.withLock({ let was = $0; $0 = false; return was }) {
                enteredWork.signal()
                _ = holdWork.wait(timeout: .now() + .seconds(5))
            }
        }
        seams.resizeSink = { size, apply throws(PTYError) in
            seenSizes.withLock { $0.append(size) }
            if failSize.withLock({ $0 }) == size { throw .resizeFailed(code: EIO) }
            try apply(size)
        }
        let session = try TerminalSession(
            executable: "/bin/sh", arguments: ["-c", "read -r _"],
            size: TerminalSize(rows: 24, columns: 80), seams: seams)
        session.start()
        defer { session.stop() }

        let sizeA = TerminalSize(rows: 30, columns: 90)
        let sizeB = TerminalSize(rows: 35, columns: 95)
        let sizeC = TerminalSize(rows: 42, columns: 110)
        session.resize(to: sizeA)
        #expect(enteredWork.wait(timeout: .now() + .seconds(5)) == .success)
        session.resize(to: sizeB)
        session.resize(to: sizeC)
        holdWork.signal()
        session.waitForPendingResizes()

        #expect(seenSizes.withLock { $0 } == [sizeC])
        #expect(session.snapshot().rows == 42 && session.snapshot().columns == 110)
        #expect(try session.pty.size() == sizeC)

        // Failing resize after sizeC succeeded keeps both grid and PTY at sizeC.
        let sizeD = TerminalSize(rows: 50, columns: 120)
        failSize.withLock { $0 = sizeD }
        session.resize(to: sizeD)
        session.waitForPendingResizes()
        #expect(session.snapshot().rows == 42 && session.snapshot().columns == 110)
        #expect(try session.pty.size() == sizeC)
    }

    @Test("stop during resize prevents late onOutput callbacks and clears isResizing")
    func stopDuringResizePreventsLateOnOutput() throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let lateOutput = Mutex(0)
        var seams = TerminalSession.Seams()
        seams.resizeCommitGate = {
            entered.signal()
            _ = release.wait(timeout: .now() + .seconds(5))
        }
        let session = try TerminalSession(
            executable: "/bin/sh", arguments: ["-c", "read -r _"],
            size: TerminalSize(rows: 24, columns: 80), seams: seams)
        session.start()
        session.onOutput = { lateOutput.withLock { $0 += 1 } }

        session.resize(to: TerminalSize(rows: 40, columns: 100))
        #expect(entered.wait(timeout: .now() + .seconds(5)) == .success)
        session.stop()
        let countAfterStop = lateOutput.withLock { $0 }
        release.signal()
        session.waitForPendingResizes()

        #expect(lateOutput.withLock { $0 } == countAfterStop)
        #expect(!session.state.withLock { $0.isResizing })
    }
}
