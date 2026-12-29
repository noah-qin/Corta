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

// `.serialized`: every test here spawns a real child process, and spawning
// in a heavily multithreaded process carries a real, if small, per-call
// risk (see `Spawn.swift`'s header comment) that scales with how many
// threads are doing how much concurrently. Running this suite's own
// spawns one at a time removes this suite's contribution to that risk
// during a parallel test run; it does not eliminate the underlying hazard.
//
// These tests spawn real children and share a machine with other spawns,
// so they wait on conditions, never on the clock: no fixed `Thread.sleep`
// before an assertion. Every wait polls the grid for the expected content;
// the only deadlines are 30-second ceilings that stop a wedged child from
// hanging the run — generous enough that reaching one means something is
// genuinely wrong, not that the machine was busy (CI is loaded too). Under
// a sanitizer even that is not generous enough; see `testTimeout`.
@Suite(.serialized) struct TerminalSessionTests {
    @Test func readsChildOutputIntoTheGrid() throws {
        let session = try TerminalSession(executable: "/bin/echo", arguments: ["hello"])
        defer { session.stop() }
        session.start()

        let text = waitForGrid(session) { $0.contains("hello") }
        #expect(
            text.contains("hello"),
            "expected the grid to contain the child's output; grid held:\n\(text)")
    }

    @Test func localScreenChangesNotifyAfterCommittingTheGrid() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        session.state.withLock { $0.terminal.feed(Array("Question".utf8)) }
        let sawBlank = Mutex<[Bool]>([])
        session.onOutput = { [weak session] in
            guard let session else { return }
            sawBlank.withLock { $0.append(session.snapshot().line(0).isEmpty) }
        }

        session.apply(.clearHistory)
        #expect(sawBlank.withLock { $0.isEmpty })
        session.apply(.clearScreen)
        session.state.withLock { $0.terminal.feed(Array("Another question".utf8)) }
        session.apply(.reset)
        #expect(sawBlank.withLock { $0 } == [true, true])
    }

    @Test func floodDoesNotHangTheReaderLoop() throws {
        // `yes` floods output; the reader thread must keep draining it
        // without the batch cap ever hanging (`PERFORMANCE.md` §2.1).
        let session = try TerminalSession(executable: "/usr/bin/yes")
        defer { session.stop() }
        session.start()

        let text = waitForGrid(session) { $0.contains("y") }
        #expect(
            text.contains("y"),
            "expected flood output in the grid; grid held:\n\(text)")
    }

    @Test func catOfALargeFileDoesNotStallTheChild() throws {
        // `cat` of a 100 MB file must not stall —
        // the reader thread has to keep draining even though the scrollback
        // (10,000 lines by default) evicts almost everything it reads.
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-cat-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: path) }

        let line = String(repeating: "x", count: 199) + "\n"
        let lineBytes = Array(line.utf8)
        // 10 MB under a sanitizer, which parses an order of magnitude more
        // slowly: still five times the scrollback, so the reader is still
        // draining what it then evicts; 100 MB alone took 108 s under TSan.
        let targetBytes = (isRunningUnderSanitizer ? 10 : 100) * 1024 * 1024
        let lineCount = targetBytes / lineBytes.count
        FileManager.default.createFile(atPath: path.path, contents: nil)
        let handle = try FileHandle(forWritingTo: path)
        for _ in 0..<lineCount { handle.write(Data(lineBytes)) }
        try handle.close()

        let session = try TerminalSession(executable: "/bin/cat", arguments: [path.path])
        defer { session.stop() }
        session.start()

        // A stalled reader never lets `cat` finish; a slow runner only makes
        // it late. CI's took 57–98 s against a 90 s ceiling (#368), so the
        // ceiling separates the two with room, not a speed target.
        let exit = session.pty.waitForExit(timeout: testTimeout(60))
        #expect(exit != nil, "cat of a large file should finish if the reader never stalls it")
    }

    @Test func controlCStopsAFloodingChild() throws {
        // The other half of the `yes` scenario: even while the reader
        // thread is draining a flood as fast as it can, writing ETX must
        // still reach the pty's line discipline and signal the child — the
        // write path is never blocked behind the read path.
        let session = try TerminalSession(executable: "/usr/bin/yes")
        defer { session.stop() }
        session.start()

        // Establish the precondition by condition, not by the clock: the
        // flood is visible in the grid before ETX is sent, so this test
        // exercises "^C reaches a *running* flood" on machines of any speed.
        let flooded = waitForGrid(session) { $0.contains("y") }
        #expect(
            flooded.contains("y"),
            "precondition: the child should be flooding before ^C is sent; grid held:\n\(flooded)")
        session.write([0x03])

        let exit = session.pty.waitForExit(timeout: testTimeout(30))
        #expect(exit != nil, "^C should terminate a flooding child well within 30s")
    }

    @Test func writeDeliversBytesToTheChild() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        session.start()

        session.write(Array("hi\n".utf8))

        let text = waitForGrid(session) { $0.contains("hi") }
        #expect(
            text.contains("hi"),
            "expected the grid to echo the written bytes; grid held:\n\(text)")
    }

    /// The grid-side reflow runs off the calling thread (measured too
    /// slow, at 100k lines, to run synchronously without stalling whoever
    /// called `resize` — see `TerminalSession.resize`'s doc comment) and
    /// signals completion through `onOutput`, the same hook a parse batch
    /// uses to wake a display link.
    @Test func resizeAppliesAsynchronouslyAndSignalsOnOutput() throws {
        let session = try TerminalSession(executable: "/bin/cat")
        defer { session.stop() }
        let signaled = DispatchSemaphore(value: 0)
        session.onOutput = { signaled.signal() }
        session.start()

        session.resize(to: TerminalSize(rows: 30, columns: 100))

        // The new grid is visible before the callback is delivered.
        try #require(signaled.wait(timeout: .now() + testTimeoutInterval(10)) == .success)
        #expect(session.snapshot().rows == 30)
        #expect(session.snapshot().columns == 100)
    }

    /// Resize ordering (a TUI redraws garbled after a window drag
    /// otherwise): the child must never be signalled a size the grid
    /// has not adopted yet, or its new-size redraw is parsed into old-size
    /// cells — permanent on the alternate screen, which is resized, never
    /// reflowed.
    ///
    /// The child arms a WINCH trap on the alternate screen; on `SIGWINCH`
    /// it redraws for the new width, drawing `END120` at row 5, column 100
    /// (1-based). `resizeWorkGate` holds the queued resize work so the test
    /// can observe what happens in the window between the resize request
    /// and its application: a wrongly-ordered implementation has already
    /// sent `TIOCSWINSZ`, so the redraw is parsed into the still-80-column
    /// grid and `END120` clamps to the right edge and wraps; the ordered
    /// one signals only after the commit, so the text lands at column 100.
    /// A session with history, its resize held between the unlocked rebuild and
    /// the commit.
    private func heldResize(
        _ body: (TerminalSession, _ release: @escaping @Sendable () -> Void) throws -> Void
    ) throws {
        let open = Mutex(false)
        var seams = TerminalSession.Seams()
        seams.resizeCommitGate = {
            while !open.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
        }
        // Stays quiet until told to speak, by the child's own timer.
        let script =
            #"i=0; while [ $i -lt 200 ]; do echo "line-$i"; i=$((i+1)); done; "#
            + #"echo READY; sleep 0.5; echo LATE; sleep 60"#
        let session = try TerminalSession(
            executable: "/bin/sh", arguments: ["-c", script], size: TerminalSize(rows: 24, columns: 80), seams: seams)
        defer {
            open.withLock { $0 = true }
            session.stop()
        }
        session.start()
        let ready = waitForGrid(session) { $0.contains("READY") }
        #expect(ready.contains("READY"))
        session.resize(to: TerminalSize(rows: 24, columns: 40))
        let deadline = SuspendingClock.now + testTimeout(10)
        while !session.state.withLock({ $0.isResizing }), SuspendingClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
        #expect(session.state.withLock { $0.isResizing })
        try body(session) { open.withLock { $0 = true } }
    }

    private func waitForColumns(_ session: TerminalSession, _ columns: Int) {
        let deadline = SuspendingClock.now + testTimeout(10)
        while session.snapshot().columns != columns, SuspendingClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    @Test func aFrameDuringAReflowDrawsTheOldSizeWithoutWaiting() throws {
        try heldResize { session, release in
            // With the reflow under the lock, this would wait out the gate.
            #expect(session.snapshot().columns == 80)
            release()
            waitForColumns(session, 40)
            #expect(session.snapshot().columns == 40)
        }
    }

    @Test func theReaderAppliesNothingDuringAReflowAndLosesNothingAfter() throws {
        try heldResize { session, release in
            // Long past the child's LATE: the bytes wait, unparsed.
            Thread.sleep(forTimeInterval: 1)
            #expect(!session.snapshot().dump().contains("LATE"))
            release()
            waitForColumns(session, 40)
            let text = waitForGrid(session) { $0.contains("LATE") }
            #expect(text.contains("LATE"))
        }
    }

    @Test func aClearDuringAReflowIsNotUndoneByItsCommit() throws {
        try heldResize { session, release in
            #expect(session.snapshot().scrollback.count > 0)
            session.apply(.clearHistory)
            #expect(session.snapshot().scrollback.isEmpty)
            release()
            waitForColumns(session, 40)
            // Redone from what the clear left; the rebuilt copy still had it.
            #expect(session.snapshot().columns == 40)
            #expect(!session.snapshot().dump(options: DumpOptions(includeScrollback: true)).contains("line-0"))
        }
    }

    @Test func aScaleChangeDuringAReflowSurvivesItsCommit() throws {
        try heldResize { session, release in
            session.updateBackingScale(3)
            release()
            waitForColumns(session, 40)
            #expect(session.snapshot().backingScale == 3)
        }
    }

    @Test func drainingAFrameDuringAReflowDoesNotSpoilTheRebuild() throws {
        var terminal = Terminal(rows: 5, columns: 20)
        terminal.feed(Array("x".utf8))
        let before = terminal.gridGeneration
        _ = terminal.takeBell()
        _ = terminal.takeProgramSignals()
        _ = terminal.takeFinishedCommand()
        _ = terminal.takeOutput()
        #expect(terminal.gridGeneration == before)
    }

    @Test func aRecordFollowsItsRowThroughAReflowOutsideTheLock() throws {
        let script =
            #"printf '\033]133;A\007'; i=0; while [ $i -lt 40 ]; do printf 'wide-line-'; i=$((i+1)); done; "#
            + #"echo; echo READY; sleep 60"#
        let session = try TerminalSession(
            executable: "/bin/sh", arguments: ["-c", script], size: TerminalSize(rows: 10, columns: 80))
        defer { session.stop() }
        session.start()
        _ = waitForGrid(session) { $0.contains("READY") }
        var inline = Terminal(rows: 10, columns: 80)
        let wide = Array(repeating: Array("wide-line-".utf8), count: 40).flatMap { $0 }
        inline.feed(Array("\u{1B}]133;A\u{07}".utf8) + wide + Array("\r\nREADY\r\n".utf8))
        inline.resize(rows: 10, columns: 40)
        session.resize(to: TerminalSize(rows: 10, columns: 40))
        waitForColumns(session, 40)
        #expect(session.commandRecords.last?.promptRow == inline.commandRecords.last?.promptRow)
        #expect(session.snapshot().cursor.row == inline.grid.cursor.row)
    }

    @Test func stoppingDuringAReflowReturnsAndTheReaderExits() throws {
        try heldResize { session, release in
            let start = SuspendingClock.now
            session.stop()
            #expect(SuspendingClock.now - start < testTimeout(5))
            release()
        }
    }

    @Test func childIsNotSignalledASizeTheGridHasNotAdopted() throws {
        let script =
            #"printf '\033[?1049h'; trap 'printf "\033[2J\033[1;1HTOP120"; printf "\033[5;100HEND120"; "#
                + #"printf "WINCH-DONE\n"' WINCH; printf 'ARMED\n'; while :; do sleep 0.05; done"#
        // Holds every queued resize until the test opens it; the only one
        // is the test's own.
        let gateOpen = Mutex(false)
        var seams = TerminalSession.Seams()
        seams.resizeWorkGate = {
            while !gateOpen.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.001) }
        }
        let session = try TerminalSession(
            executable: "/bin/sh",
            arguments: ["-c", script],
            size: TerminalSize(rows: 24, columns: 80),
            seams: seams)
        defer { session.stop() }
        session.start()

        let armed = waitForGrid(session) { $0.contains("ARMED") }
        #expect(
            armed.contains("ARMED"),
            "precondition: the child should have armed its WINCH trap; grid held:\n\(armed)")

        session.resize(to: TerminalSize(rows: 24, columns: 120))

        // With the resize held, a wrongly-ordered implementation still
        // reaches the child: its redraw is parsed into the stale grid. Give
        // that window a real chance to happen; with the ordered
        // implementation the child has not been signalled at all, so this
        // poll simply expires.
        _ = waitForGrid(session, timeout: .seconds(1)) { $0.contains("WINCH-DONE") }
        gateOpen.withLock { $0 = true }

        let text = waitForGrid(session) { $0.contains("WINCH-DONE") }
        #expect(
            text.contains("WINCH-DONE"),
            "expected the child's SIGWINCH redraw in the grid; grid held:\n\(text)")
        #expect(
            text.contains("rows: 24 columns: 120"),
            "expected the grid at the new size; grid held:\n\(text)")

        // Row 5 (0-based row 4) must hold END120 starting at column 100
        // (0-based 99) — neither clamped to the old right edge nor wrapped
        // onto the next row, which is how the stale-grid parse shows up.
        let row5 = dumpRow(text, row: 4)
        let expected = String(repeating: " ", count: 99) + "END120"
        #expect(
            row5?.contains(expected) == true,
            "expected END120 at row 5, column 100; row 5 held: \(row5 ?? "<missing>")\nfull grid:\n\(text)")
    }

    /// The content of dump row `row` (0-based screen row), or nil if the
    /// dump has no such row.
    private func dumpRow(_ dump: String, row: Int) -> String? {
        let digits = String(row)
        let prefix = String(repeating: " ", count: max(0, 4 - digits.count)) + "\(row) |"
        return dump.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }).map(String.init)
    }

    /// Polls the grid until `condition` accepts its dump, or the hang
    /// ceiling expires — see the suite header. Returns the last dump either
    /// way, so a failing expectation can show what the grid actually held.
    private func waitForGrid(
        _ session: TerminalSession, timeout: Duration = testTimeout(30),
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

extension TerminalSessionTests {
    @Test func stopWakesAllResizeWaitersWithoutWaitingForCommit() throws {
        try heldResize { session, _ in
            let finished = DispatchGroup()
            let results = Mutex<[Bool]>([])
            // A shared queue can be starved while this test is blocking.
            // Give each waiter a thread and a distinct signal so a spurious
            // wakeup cannot stand in for the other waiter's arrival.
            let arrivals = (0..<2).map { _ in
                let arrived = DispatchSemaphore(value: 0)
                finished.enter()
                Thread.detachNewThread {
                    defer { finished.leave() }
                    let committed = session.waitOutResize { arrived.signal() }
                    results.withLock { $0.append(committed) }
                }
                return arrived
            }
            for arrived in arrivals {
                try #require(arrived.wait(timeout: .now() + testTimeoutInterval(2)) == .success)
            }
            #expect(results.withLock { $0.isEmpty })
            session.stop()
            #expect(finished.wait(timeout: .now() + testTimeoutInterval(2)) == .success)
            #expect(results.withLock { $0 } == [false, false])
            #expect(!session.waitOutResize())
        }
    }
}
