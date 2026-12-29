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
import Synchronization
import Testing
@testable import CortaTerminal

@Suite(.serialized)
struct TerminalSessionIOFailureTests {
    private func wait(_ condition: () -> Bool) -> Bool {
        let deadline = SuspendingClock.now + testTimeout(5)
        while !condition(), SuspendingClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        return condition()
    }

    @Test func aReaderFailureIsReportedWithALiveChildAndReplayed() throws {
        var seams = TerminalSession.Seams()
        seams.readerSource = ReaderSource(read: { _ in throw PTYError.ioFailed(code: EINVAL) }, isReadable: { false })
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        let failures = Mutex<[TerminalSession.IOFailure]>([])
        session.onIOFailure = { failure in
            // The callback can read the session: it is outside the state lock.
            _ = session.snapshot()
            failures.withLock { $0.append(failure) }
        }
        session.start()
        #expect(wait { !failures.withLock { $0.isEmpty } })
        #expect(session.pty.exitStatus == nil)
        #expect(session.ioFailure?.operation == .read)
        #expect(session.write([65]) == .failed)
        let replay = Mutex<[TerminalSession.IOFailure]>([])
        session.onIOFailure = { failure in replay.withLock { $0.append(failure) } }
        #expect(replay.withLock { $0 } == failures.withLock { $0 })
        #expect(failures.withLock { $0.count } == 1)
    }

    @Test(arguments: [false, true])
    func stopReapsAHangupIgnoringChildWithoutAReader(readerFailed: Bool) throws {
        var seams = TerminalSession.Seams()
        seams.hangupGracePeriod = .milliseconds(100)
        seams.readerSource = ReaderSource(read: { _ in throw PTYError.ioFailed(code: EINVAL) }, isReadable: { false })
        let session = try TerminalSession(
            executable: "/bin/sh", arguments: ["-c", "trap '' HUP; printf READY; exec sleep 30"], seams: seams)
        let pty = session.pty
        defer {
            session.stop()
            pty.signalProcessGroup(SIGKILL)
            _ = pty.waitForExit()
        }
        try #require(pty.readOutput(containing: "READY").contains("READY"))
        if readerFailed {
            session.start()
            try #require(wait { session.ioFailure?.operation == .read })
        }
        #expect(pty.exitStatus == nil)
        session.stop()
        #expect(pty.waitForExit(timeout: testTimeout(2)) == .signalled(signal: SIGKILL))
    }

    @Test func aWriterFailureDiscardsLaterChunksAndRejectsFurtherInput() throws {
        var seams = TerminalSession.Seams()
        let attempts = Mutex(0)
        seams.writerSink = { _ in
            attempts.withLock { $0 += 1 }
            throw PTYError.ioFailed(code: EBADF)
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        let failures = Mutex<[TerminalSession.IOFailure]>([])
        session.onIOFailure = { failure in failures.withLock { $0.append(failure) } }
        #expect(session.write(chunks: [[1], [2], [3]]) == .accepted)
        #expect(wait { !failures.withLock { $0.isEmpty } })
        #expect(attempts.withLock { $0 } == 1)
        #expect(session.ioFailure?.operation == .write)
        #expect(session.write([4]) == .failed)
        #expect(failures.withLock { $0.count } == 1)
    }

    /// `EIO` on a write is Darwin saying the last replica holder closed it —
    /// a child that exited (or left its terminal) with input still queued,
    /// not a fault. It must not raise the runtime-failure view, nor stop the
    /// reader from reporting the exit.
    @Test func aWriteAfterTheReplicaClosedIsAHangupNotAFailure() throws {
        var seams = TerminalSession.Seams()
        let attempts = Mutex(0)
        seams.writerSink = { _ in
            attempts.withLock { $0 += 1 }
            throw PTYError.ioFailed(code: EIO)
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        let failures = Mutex(0)
        session.onIOFailure = { _ in failures.withLock { $0 += 1 } }
        #expect(session.write(chunks: [[1], [2], [3]]) == .accepted)
        #expect(wait { session.write([4]) == .stopped })
        #expect(attempts.withLock { $0 } == 1, "queued input after the hangup is dropped")
        session.waitForQueuedWrites()
        #expect(session.ioFailure == nil)
        #expect(failures.withLock { $0 } == 0)
    }

    /// End of file with the child still alive: it gave up its terminal, so
    /// nothing reaches the pane again and no exit will say so. Reported as
    /// a failure, which offers recovery, once the hangup grace has passed.
    @Test func endOfFileWithoutAnExitIsReportedAfterTheGrace() throws {
        var seams = TerminalSession.Seams()
        seams.readerSource = ReaderSource(read: { _ in 0 }, isReadable: { false })
        seams.hangupGracePeriod = .milliseconds(200)
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        let failures = Mutex<[TerminalSession.IOFailure]>([])
        session.onIOFailure = { failure in failures.withLock { $0.append(failure) } }
        session.start()
        #expect(wait { !failures.withLock { $0.isEmpty } })
        #expect(failures.withLock { $0.first?.operation } == .read)
        #expect(session.pty.exitStatus == nil)
    }

    /// A write the owner's `stop()` interrupts fails because the session is
    /// going away, not because anything broke: that error must not surface
    /// as a failure. Every caller of `reportIOFailure` but this one checks
    /// `stopped` itself, so this is the test that pins its own guard.
    @Test func aWriteFailingAfterStopIsNotReported() throws {
        var seams = TerminalSession.Seams()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        seams.writerSink = { _ in
            entered.signal()
            release.wait()
            throw PTYError.ioFailed(code: EBADF)
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        let failures = Mutex(0)
        session.onIOFailure = { _ in failures.withLock { $0 += 1 } }
        #expect(session.write([1]) == .accepted)
        #expect(entered.wait(timeout: .now() + testTimeoutInterval(5)) == .success)
        session.stop()
        release.signal()
        session.waitForQueuedWrites()
        #expect(session.ioFailure == nil)
        #expect(failures.withLock { $0 } == 0)
    }

    @Test func ownerShutdownDoesNotReportAnIOFailure() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        let failures = Mutex(0)
        let exited = Mutex(false)
        session.onIOFailure = { _ in failures.withLock { $0 += 1 } }
        session.onChildExit = { _ in exited.withLock { $0 = true } }
        session.start()
        session.stop()
        #expect(session.write([65]) == .stopped)
        // Reporting the exit is the reader's last act; a failure it reported
        // on the way would have come first, and instead of the exit.
        #expect(wait { exited.withLock { $0 } })
        #expect(failures.withLock { $0 } == 0)
    }
}
