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

import AppKit
import Darwin
import Synchronization
import Testing

@testable import Corta
@testable import CortaTerminal

/// Every close path (pane, window, quit) must run the same explicit,
/// idempotent teardown: `TerminalSession.deinit` cannot be relied on because
/// the reader thread retains the session until its loop exits.
///
/// `.serialized` and real children, for the same reasons as the core's
/// `TerminalSessionLifecycleTests`. Other suites still run concurrently, so
/// observe only the child, descriptor and reader owned by this pane.
@MainActor
@Suite(.serialized, .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct PaneTeardownTests {
    /// Loads the pane's view, which builds the renderer and spawns the child
    /// exactly as a window would.
    private func makePane(preset: Preset? = nil) -> TerminalPaneViewController {
        let pane = TerminalPaneViewController()
        pane.preset = preset
        _ = pane.view
        return pane
    }

    @Test func teardownTerminatesTheChildProcess() async throws {
        let pane = makePane()
        let session = try #require(pane.session)
        let pid = session.pty.processIdentifier
        #expect(kill(pid, 0) == 0, "the child should be alive before teardown")

        pane.teardown()

        #expect(await exited(session.pty), "teardown must let the child be reaped")
        #expect(
            kill(pid, 0) == -1 && errno == ESRCH,
            "the child PID must be gone after teardown, not merely signalled")
    }

    /// Found by opening and closing windows: each closed window left its
    /// terminal view behind, and with it the view's drawables — about 33 MB
    /// a window, for as long as Corta ran. `onKeyBytes` captured the view it
    /// is stored on, so the view kept itself alive once its pane was gone.
    @Test func aTornDownPaneLetsGoOfItsTerminalView() async throws {
        weak var view: TerminalView?
        var session: TerminalSession?
        autoreleasepool {
            let pane = makePane()
            view = pane.terminalView
            session = pane.session
            #expect(view != nil)
            pane.teardown()
        }
        if let session { _ = await exited(session.pty) }
        #expect(view == nil, "a closed pane's terminal view is still alive")
    }

    @Test func teardownIsIdempotent() async throws {
        let pane = makePane()
        let session = try #require(pane.session)
        let pid = session.pty.processIdentifier

        pane.teardown()
        // A pane can be reached by two close paths (its own `closePane` and
        // its window's close); the second pass must be a no-op.
        pane.teardown()

        #expect(await exited(session.pty))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func closingASplitPaneTearsDownItsSession() async throws {
        let split = SplitViewController()
        _ = split.view
        let first = try #require(split.panes.first)
        split.splitFocusedPane(orientation: .columns)
        let second = try #require(split.panes.first { $0 !== first })
        let session = try #require(second.session)
        let pid = session.pty.processIdentifier

        split.closePane(second)

        #expect(await exited(session.pty))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        // The surviving pane is untouched.
        #expect(first.session != nil)
        #expect(kill(first.session.pty.processIdentifier, 0) == 0)
        first.teardown()
    }

    @Test func windowTeardownStopsEveryPane() async throws {
        let split = SplitViewController()
        _ = split.view
        split.splitFocusedPane(orientation: .rows)
        let sessions = split.panes.compactMap(\.session)
        #expect(sessions.count == 2)

        split.teardown()

        for session in sessions {
            #expect(
                await exited(session.pty),
                "every pane's child must be reaped by the window-level teardown")
        }
    }

    @Test func teardownRecoversFileDescriptorsAndThreads() async throws {
        // Keep the child alive and idle until teardown, independent of shell startup files.
        var preset = Preset(name: "reader-teardown")
        preset.shell = "/bin/sh"
        preset.arguments = ["-c", "exec /bin/cat"]
        let pane = makePane(preset: preset)
        defer { pane.teardown() }
        let session = try #require(pane.session)
        let pty = session.pty
        // Wait for a live reader parked on the PTY and its wakeup pipe.
        try #require(await waitUntilTrue(timeout: .seconds(10)) { pty.readinessWaiters > 0 })
        let reader = Mutex<Thread?>(nil)
        let notify = session.onChildExit
        session.onChildExit = { exit in
            reader.withLock { $0 = Thread.current }
            notify?(exit)
        }

        // Closing the primary removes its watch. A concurrent open can reuse
        // the number, but cannot inherit a watch in this private queue.
        let queue = kqueue()
        try #require(queue >= 0)
        defer { close(queue) }
        var watch = kevent(
            ident: UInt(pty.fileDescriptor), filter: Int16(EVFILT_READ),
            flags: UInt16(EV_ADD | EV_DISABLE), fflags: 0, data: 0, udata: nil)
        let added = kevent(queue, &watch, 1, nil, 0, nil)
        try #require(added == 0, "could not watch the live PTY")

        pane.teardown()
        #expect(await exited(pty))
        #expect(pty.isClosed)
        #expect(await waitUntilTrue(timeout: .seconds(10)) {
            reader.withLock { $0?.isFinished == true }
        }, "the pane's reader thread must finish")
        #expect(pty.callsInFlight == 0)
        #expect(pty.readinessWaiters == 0)

        watch.flags = UInt16(EV_DELETE)
        let deleted = kevent(queue, &watch, 1, nil, 0, nil)
        let code = errno
        #expect(deleted == -1 && (code == ENOENT || code == EBADF),
            "the PTY watch survived teardown or could not be checked (result \(deleted), errno \(code))")
    }

    /// Whether the child has exited within `timeout` — polled with a
    /// non-blocking reap and an *async* sleep. This suite is `@MainActor`,
    /// and the blocking `waitForExit(timeout:)` would hold the main thread
    /// for up to ten seconds per test while a slow child shuts down; on the
    /// CI runner that starves every other main-actor test in the run and
    /// fails them on their own timeouts.
    private func exited(_ pty: PTY, timeout: Duration = .seconds(10)) async -> Bool {
        let deadline = SuspendingClock.now + timeout * testTimeoutScale
        while SuspendingClock.now < deadline {
            if pty.waitForExit(timeout: .zero) != nil { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return pty.waitForExit(timeout: .zero) != nil
    }

    private func waitUntilTrue(
        timeout: Duration, _ condition: () -> Bool
    ) async -> Bool {
        let deadline = SuspendingClock.now + timeout * testTimeoutScale
        while SuspendingClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
