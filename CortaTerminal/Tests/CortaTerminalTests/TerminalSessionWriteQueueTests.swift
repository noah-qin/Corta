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
import Synchronization
import Testing

@testable import CortaTerminal

// Only a short key on an idle PTY can bypass the bounded FIFO. Queued
// writes have a serial drain. Tests can use the `writerSink` seam to
// gate and record outbound bytes deterministically. Like
// `TerminalSessionTests`, they wait on conditions, never on the clock.
// The only deadlines are hang ceilings (see that suite's header).
@Suite(.serialized) struct TerminalSessionWriteQueueTests {
    /// Keyboard input and the parser's query replies share one FIFO: a DA1
    /// query fed to the reader between two user writes must reach the pty
    /// between those same two writes — a reply written synchronously from
    /// the reader thread could interleave with a main-thread `write` byte
    /// stream.
    @Test func pendingInputCoversQueuedAndInFlightWrites() throws {
        let open = Mutex(false)
        var seams = TerminalSession.Seams()
        seams.writerSink = { _ in
            let deadline = SuspendingClock.now + testTimeout(10)
            while !open.withLock({ $0 }), SuspendingClock.now < deadline { Thread.sleep(forTimeInterval: 0.001) }
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer {
            open.withLock { $0 = true }
            session.stop()
        }
        #expect(!session.hasPendingInput)
        session.write(Array("a".utf8))
        #expect(session.hasPendingInput)
        open.withLock { $0 = true }
        session.waitForQueuedWrites()
        #expect(!session.hasPendingInput)
    }

    @Test func userInputAndProtocolRepliesKeepTheirEnqueueOrder() throws {
        var seams = TerminalSession.Seams()

        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in recorded.withLock { $0.append(chunk) } }

        // Feed exactly one primary-DA query (ESC [ c), then end of file —
        // but not before the first user write has been recorded. Without
        // that gate the reader races the test's own `write`, and which of
        // the two is enqueued first is a coin toss rather than the property
        // under test: this suite asserts that bytes *leave* in the order
        // they were enqueued, not that the test won the race to enqueue
        // first. Thread sanitizer changes the timing enough to lose that
        // race reliably, which is how the gap was found.
        let queryDelivered = Mutex(false)
        let mayDeliverQuery = Mutex(false)
        seams.readerSource = ReaderSource(
            read: { buffer in
                // Waits rather than returning 0: a zero-length read is end
                // of file to the reader, which would stop it before the gate
                // ever opened. Bounded so a mistake here fails rather than
                // hangs.
                let deadline = SuspendingClock.now + .seconds(10)
                while !mayDeliverQuery.withLock({ $0 }), SuspendingClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.002)
                }
                let already = queryDelivered.withLock { delivered -> Bool in
                    let was = delivered
                    delivered = true
                    return was
                }
                guard !already else { return 0 }
                let query: [UInt8] = [0x1B, 0x5B, 0x63]
                query.withUnsafeBytes { buffer.copyMemory(from: $0) }
                return query.count
            },
            isReadable: { false }
        )
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        session.start()

        let userBefore: [UInt8] = [0x41]  // "A"
        session.write(userBefore)
        let firstDrained = awaitRecording(recorded, count: 1)
        #expect(firstDrained, "expected the first user write to drain")

        // Only now let the query through, so the reply is enqueued strictly
        // after the first user write and strictly before the second.
        mayDeliverQuery.withLock { $0 = true }

        // The reply is enqueued once the reader has fed the query; waiting
        // for it in the recorded stream is what orders the second user write
        // after the reply's enqueue, making the FIFO assertion meaningful.
        let replyWritten = awaitRecording(recorded, count: 2)
        #expect(replyWritten, "expected the DA reply to be written")
        let userAfter: [UInt8] = [0x42]  // "B"
        session.write(userAfter)
        let secondDrained = awaitRecording(recorded, count: 3)
        #expect(secondDrained, "expected the second user write to drain")

        let chunks = recorded.withLock { $0 }
        #expect(chunks.count == 3, "expected exactly input, reply, input; got \(chunks)")
        #expect(chunks[0] == userBefore)
        #expect(chunks[1].first == 0x1B, "expected the fixed-format DA reply; got \(chunks[1])")
        #expect(chunks[2] == userAfter)
    }

    /// A batch of queries cannot queue replies without bound: 1 MiB of DA1
    /// queries asks for ~3.8 MB of answers in one read batch, and every one
    /// was admitted at once. Replies stop at the per-batch budget, and the
    /// ones that go out are whole — an answer cut in half would reach the
    /// child as input it never asked for.
    @Test func aBatchOfQueriesQueuesAtMostTheReplyBudget() throws {
        var seams = TerminalSession.Seams()
        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in recorded.withLock { $0.append(chunk) } }

        let query: [UInt8] = [0x1B, 0x5B, 0x63]
        let payload = Array(
            Array(repeating: query, count: (1024 * 1024) / query.count).joined())
        let offset = Mutex(0)
        seams.readerSource = ReaderSource(
            read: { buffer in
                offset.withLock { position -> Int in
                    let count = min(buffer.count, payload.count - position)
                    guard count > 0 else { return 0 }
                    payload[position..<(position + count)].withUnsafeBytes {
                        buffer.copyMemory(from: $0)
                    }
                    position += count
                    return count
                }
            },
            isReadable: { offset.withLock { $0 < payload.count } }
        )
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        session.start()

        let written = awaitRecording(recorded, count: 1)
        #expect(written, "expected the replies to be written")
        let chunks = recorded.withLock { $0 }
        let total = chunks.reduce(0) { $0 + $1.count }
        let reply = Array("\u{1B}[?62;1;22c".utf8)
        #expect(total > 0)
        #expect(total <= TerminalSession.maxResponseBytesPerBatch, "queued \(total) bytes of replies")
        #expect(total % reply.count == 0, "a reply was cut: \(total) bytes")
        #expect(chunks.allSatisfy { $0.starts(with: reply) })
    }

    /// `write` must not block behind a write that is itself stuck (a child
    /// that has stopped reading). The sink's gate parks the drain on the
    /// first chunk; the test thread then calling `write` again *returning at
    /// all* is the assertion — a synchronous implementation hangs here.
    @Test func writeDoesNotBlockBehindAStalledWrite() throws {
        var seams = TerminalSession.Seams()

        let gateOpen = Mutex(false)
        let sinkEntered = Mutex(false)
        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in
            sinkEntered.withLock { $0 = true }
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
            recorded.withLock { $0.append(chunk) }
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        session.start()

        let first: [UInt8] = [1, 1, 1]
        let second: [UInt8] = [2, 2, 2]
        session.write(first)
        #expect(
            awaitCondition { sinkEntered.withLock { $0 } },
            "precondition: the drain should be parked inside the gated sink")

        // Must return promptly even though the previous chunk is stuck.
        session.write(second)

        gateOpen.withLock { $0 = true }
        let bothDrained = awaitRecording(recorded, count: 2)
        #expect(bothDrained, "expected both writes to drain once unblocked")
        let chunks = recorded.withLock { $0 }
        #expect(chunks == [first, second])
    }

    /// Cancellation: `stop()` drops everything still queued. The drain is
    /// parked on chunk A by the gate; B is pending behind it and C is
    /// submitted after the stop — neither may ever reach the sink.
    @Test func stopDiscardsPendingWrites() throws {
        var seams = TerminalSession.Seams()

        let gateOpen = Mutex(false)
        let sinkEntered = Mutex(false)
        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in
            sinkEntered.withLock { $0 = true }
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
            recorded.withLock { $0.append(chunk) }
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        session.start()

        let chunkA: [UInt8] = [0x0A]
        let chunkB: [UInt8] = [0x0B]
        let chunkC: [UInt8] = [0x0C]
        session.write(chunkA)
        #expect(
            awaitCondition { sinkEntered.withLock { $0 } },
            "precondition: the drain should be parked inside the gated sink")
        session.write(chunkB)

        session.stop()
        session.write(chunkC)  // rejected: the session is stopped
        gateOpen.withLock { $0 = true }

        // A was already inside the sink when stop ran, so it completes; B
        // was pending and C post-stopped, so the recorded stream can only
        // ever be [A] — wait for A, then assert nothing else arrived.
        let inflightCompleted = awaitRecording(recorded, count: 1)
        #expect(inflightCompleted, "expected the in-flight write to complete")
        let chunks = recorded.withLock { $0 }
        #expect(chunks == [chunkA], "stop must discard queued writes; got \(chunks)")
    }

    /// Back-pressure: the queue is bounded. With the drain parked, 1 MB
    /// chunks take the backlog past the 4 MB cap; the first chunk that
    /// arrives while the backlog already exceeds the cap is dropped —
    /// keyboard input is never buffered without bound.
    @Test func backlogBeyondTheCapIsDropped() throws {
        var seams = TerminalSession.Seams()

        let gateOpen = Mutex(false)
        let sinkEntered = Mutex(false)
        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in
            sinkEntered.withLock { $0 = true }
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
            recorded.withLock { $0.append(chunk) }
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        session.start()

        let megabyte = 1024 * 1024
        let chunks = (0..<7).map { UInt8($0) }.map { byte in
            [UInt8](repeating: byte, count: megabyte)
        }
        session.write(chunks[0])
        #expect(
            awaitCondition { sinkEntered.withLock { $0 } },
            "precondition: the drain should be parked inside the gated sink")
        for chunk in chunks.dropFirst() {
            session.write(chunk)
        }

        gateOpen.withLock { $0 = true }
        // One chunk is in the sink and does not count. Four more fill the
        // 4 MB queue exactly; the sixth and seventh writes do not fit and
        // are dropped whole. Compare by marker byte, not by value equality.
        let acceptedDrained = awaitRecording(recorded, count: 5)
        #expect(acceptedDrained, "expected the accepted writes to drain")
        let markers = recorded.withLock { $0.map { $0.first ?? 0xFF } }
        #expect(
            markers == [0, 1, 2, 3, 4],
            "a write that would pass 4 MB is dropped; drained markers: \(markers)")
    }

    /// The queueing decision itself must be observable, not just its
    /// eventual effect on what the child receives — a caller that can react
    /// (a paste chunking itself) needs to know a chunk was dropped without
    /// waiting to see whether it was ever echoed back.
    @Test func writeReportsAcceptedBackpressuredAndStopped() throws {
        var seams = TerminalSession.Seams()

        let gateOpen = Mutex(false)
        let sinkEntered = Mutex(false)
        seams.writerSink = { chunk in
            sinkEntered.withLock { $0 = true }
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
            _ = chunk
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        session.start()

        let megabyte = 1024 * 1024
        let first = [UInt8](repeating: 0, count: megabyte)
        #expect(session.write(first) == .accepted)
        #expect(
            awaitCondition { sinkEntered.withLock { $0 } },
            "precondition: the drain should be parked inside the gated sink")

        // The in-flight chunk does not count. Four more megabytes fill the
        // queue; the next megabyte would pass the cap and is refused whole.
        for _ in 0..<4 {
            #expect(session.write([UInt8](repeating: 1, count: megabyte)) == .accepted)
        }
        #expect(session.write([UInt8](repeating: 2, count: megabyte)) == .backpressured)

        gateOpen.withLock { $0 = true }
        session.stop()
        #expect(session.write([1]) == .stopped)
    }
}

extension TerminalSessionWriteQueueTests {
    /// A paste is queued whole or not at all: cut short after `ESC[200~`, the
    /// shell would wait in paste mode for an `ESC[201~` that never comes.
    @Test func aChunkedPasteIsQueuedWholeOrNotAtAll() throws {
        var seams = TerminalSession.Seams()

        let gateOpen = Mutex(false)
        let sinkEntered = Mutex(false)
        let recorded = Mutex<[[UInt8]]>([])
        seams.writerSink = { chunk in
            sinkEntered.withLock { $0 = true }
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
            recorded.withLock { $0.append(chunk) }
        }
        let session = try TerminalSession(executable: "/bin/cat", seams: seams)
        defer { session.stop() }
        session.start()

        let megabyte = 1024 * 1024
        session.write([UInt8](repeating: 0, count: megabyte))
        #expect(
            awaitCondition { sinkEntered.withLock { $0 } },
            "precondition: the drain should be parked inside the gated sink")

        // Four megabytes fit beside the in-flight chunk. Two more do not,
        // and none of that second paste is queued.
        let fitting = (1...4).map { [UInt8](repeating: UInt8($0), count: megabyte) }
        #expect(session.write(chunks: fitting) == .accepted)
        let oversized = (5...6).map { [UInt8](repeating: UInt8($0), count: megabyte) }
        #expect(session.write(chunks: oversized) == .backpressured)

        gateOpen.withLock { $0 = true }
        let drained = awaitRecording(recorded, count: 5)
        #expect(drained, "expected the fitting paste to drain")
        let markers = recorded.withLock { $0.map { $0.first ?? 0xFF } }
        #expect(markers == [0, 1, 2, 3, 4])
    }

    @Test func idleKeyBypassesDispatchButNeverAnEarlierPaste() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        session.start()
        let first = String(repeating: "x", count: 64)  // Largest direct key.
        session.writerQueue.suspend()
        do {
            defer { session.writerQueue.resume() }
            #expect(session.write(Array(first.utf8)) == .accepted)
            let text = awaitGrid(session, timeout: testTimeout(5)) { $0.contains(first) }
            #expect(text.contains(first))
            #expect(!session.hasPendingInput)
            #expect(session.write(paste: [Array("-middle".utf8)], closing: nil) == .accepted)
            #expect(session.hasPendingPaste)
            #expect(session.write(Array("-last".utf8)) == .accepted)
            #expect(session.pendingWrites.withLock { $0.bytes } == 12)
        }
        let expected = first + "-middle-last"
        let combined = awaitGrid(session) { $0.contains(expected) }
        #expect(combined.contains(expected))
        #expect(!session.hasPendingPaste)
    }

    /// Hold the status check long enough for stop to begin. The key must
    /// already own the queue, and once released must observe the stop.
    @Test func stoppingDuringKeyAdmissionRejectsTheDirectWrite() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        let result = Mutex<TerminalSession.WriteOutcome?>(nil)
        let finished = DispatchGroup()
        let timeout = testTimeout(5)
        // Both workers must make progress while the test holds callbacks,
        // even when every thread in the shared pool is busy.
        let (checking, stopping) = session.callbacks.withLock { _ in
            finished.enter()
            Thread.detachNewThread {
                defer { finished.leave() }
                let outcome = session.write([0x61])
                result.withLock { $0 = outcome }
            }
            let checking = awaitCondition(timeout: timeout) {
                session.pendingWrites.withLockIfAvailable { _ in true } == nil
            }
            finished.enter()
            Thread.detachNewThread {
                defer { finished.leave() }
                session.stop()
            }
            return (checking, awaitCondition(timeout: timeout) { session.isStopped })
        }
        #expect(checking)
        #expect(stopping)
        try #require(finished.wait(timeout: .now() + testTimeoutInterval(5)) == .success)
        #expect(result.withLock { $0 } == .stopped)
        #expect(!session.hasPendingInput)
    }

    /// End to end, with the real pty as the sink: queued writes reach the
    /// child in FIFO order.
    @Test func queuedWritesReachTheChildInOrder() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        session.start()

        session.write(Array("AAA\n".utf8))
        session.write(Array("BBB\n".utf8))
        session.write(Array("CCC\n".utf8))

        let dump = awaitGrid(session) {
            $0.contains("AAA") && $0.contains("BBB") && $0.contains("CCC")
        }
        guard let indexA = dump.range(of: "AAA"),
              let indexB = dump.range(of: "BBB"),
              let indexC = dump.range(of: "CCC")
        else {
            Issue.record("expected all three markers echoed; grid held:\n\(dump)")
            return
        }
        #expect(
            indexA.lowerBound < indexB.lowerBound && indexB.lowerBound < indexC.lowerBound,
            "expected the markers echoed in write order; grid held:\n\(dump)")
    }

    // MARK: - Condition waiting (see TerminalSessionTests' header)

    private func awaitCondition(
        timeout: Duration = .seconds(30),
        until condition: () -> Bool
    ) -> Bool {
        let deadline = SuspendingClock.now + timeout
        while !condition(), SuspendingClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition()
    }

    private func awaitRecording(
        _ recorded: borrowing Mutex<[[UInt8]]>, count: Int,
        timeout: Duration = .seconds(30)
    ) -> Bool {
        awaitCondition(timeout: timeout) { recorded.withLock { $0.count } >= count }
    }

    private func awaitGrid(
        _ session: TerminalSession, timeout: Duration = .seconds(30),
        until condition: (String) -> Bool
    ) -> String {
        let deadline = SuspendingClock.now + timeout
        var dump = session.snapshot().dump()
        while !condition(dump), SuspendingClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
            dump = session.snapshot().dump()
        }
        return dump
    }
}
