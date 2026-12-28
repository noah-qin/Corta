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
import Darwin
import Dispatch
import Synchronization

/// A pseudoterminal and the process running on it. Off the main thread
/// (D04) and owned by a session, never a singleton (D07).
public final class PTY: @unchecked Sendable {
    /// Owned by this object; do not close it. A bare number: after `close()`
    /// it may name another file, so a caller that polls it directly must
    /// stop once the session has.
    public var fileDescriptor: Int32 { descriptor.number }

    /// System calls on the primary still running (`GuardedDescriptor`).
    var callsInFlight: Int { descriptor.callsInFlight }

    /// `close()` has been called. The number itself is released once
    /// `callsInFlight` reaches zero. For tests.
    var isClosed: Bool { descriptor.isClosed }

    /// Readiness `poll`s the primary has waited on. Tests count them to prove
    /// that a wait that should be indefinite does not wake repeatedly.
    var readinessPollCount: Int { closeWakeup.withLock { $0?.pollCount ?? 0 } }

    /// Current readiness waits holding the close pipe. Unlike a call on
    /// the primary, a wait here excludes successful partial writes. For tests.
    var readinessWaiters: Int { closeWakeup.withLock { $0?.readEnd.callsInFlight ?? 0 } }

    /// Every system call on the primary goes through this, so a `close()` on
    /// another thread can never hand an in-flight call a recycled number.
    private let descriptor: GuardedDescriptor
    /// Created on the first readiness wait; close wakes an indefinite poll.
    private let closeWakeup = Mutex<PTYCloseWakeup?>(nil)

    /// Also the group and session id (`POSIX_SPAWN_SETSID`).
    public let processIdentifier: pid_t

    private struct State {
        var exit: ProcessExit?
        /// Two reapers never race for one status.
        var isReaping = false
        /// Test gate after waitpid, while the pid is owned by the reaper.
        var beforeExitPublication: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    /// `foregroundProgram`'s last reading (`PTY+ForegroundProgram.swift`).
    let foregroundProgramCache = Mutex<ForegroundProgramCache?>(nil)
    private let exited = DispatchGroup()
    private let exitQueue: DispatchQueue
    private let exitSource: DispatchSourceProcess
    private let terminationHandler: (@Sendable (ProcessExit) -> Void)?

    // MARK: - Spawning

    /// - Parameters:
    ///   - executable: absolute; `PATH` is not searched.
    ///   - arguments: after the executable, which is `argv[0]`.
    ///   - environment: sanitised by default (`ChildEnvironment`).
    ///   - size: applied before the child starts, so it never sees 0×0.
    ///   - workingDirectory: where the child starts; nil inherits Corta's.
    ///   - resolvedDirectory: use this open directory for an approved path.
    ///     Its path must match workingDirectory.
    ///   - terminationHandler: once, off the main thread, when reaped.
    public static func spawn(
        executable: String,
        arguments: [String] = [],
        environment: [String: String] = ChildEnvironment.default(),
        size: TerminalSize = TerminalSize(),
        workingDirectory: String? = nil,
        resolvedDirectory: ResolvedDirectory? = nil,
        terminationHandler: (@Sendable (ProcessExit) -> Void)? = nil
    ) throws(PTYError) -> PTY {
        let pair = try openPair()
        let (primary, replica, path) = (pair.primary, pair.replica, pair.path)

        var windowSize = size.winsize
        guard ioctl(replica, TIOCSWINSZ, &windowSize) == 0 else {
            let code = errno
            Darwin.close(replica)
            Darwin.close(primary)
            throw .resizeFailed(code: code)
        }
        // `Spawn.child` closes `replica` the instant `corta-exec` holds its own —
        // see the close site for why the timing matters.
        let pid: pid_t
        do {
            pid = try Spawn.child(
                Spawn.Command(
                    executable: executable, arguments: arguments, environment: environment,
                    workingDirectory: workingDirectory, resolvedDirectory: resolvedDirectory),
                replicaPath: path, parentReplica: replica)
        } catch {
            Darwin.close(primary)
            throw error
        }

        return PTY(
            fileDescriptor: primary,
            processIdentifier: pid,
            terminationHandler: terminationHandler
        )
    }

    private init(
        fileDescriptor: Int32,
        processIdentifier: pid_t,
        terminationHandler: (@Sendable (ProcessExit) -> Void)?
    ) {
        self.descriptor = GuardedDescriptor(fileDescriptor)
        self.processIdentifier = processIdentifier
        self.terminationHandler = terminationHandler
        // `.userInitiated`, matching `waitForExit`'s callers: a `DispatchGroup`
        // does not propagate its waiter's QoS, so a default queue would be a
        // priority inversion.
        self.exitQueue = DispatchQueue(
            label: "com.corta.pty.child.\(processIdentifier)", qos: .userInitiated)
        // `NOTE_EXIT`, not a `SIGCHLD` handler: signal dispositions are
        // process-wide.
        self.exitSource = DispatchSource.makeProcessSource(
            identifier: processIdentifier, eventMask: .exit, queue: exitQueue
        )
        exited.enter()
        exitSource.setEventHandler { [weak self] in
            _ = self?.reap(blocking: true)
        }
        exitSource.resume()
    }

    deinit {
        exitSource.cancel()
        descriptor.close()
        if state.withLock({ $0.exit == nil }) { exited.leave() }
    }

    /// A pseudo-terminal's two descriptors and the replica's device path.
    private struct Pair {
        var primary: Int32
        var replica: Int32
        var path: String
    }

    private static func openPair() throws(PTYError) -> Pair {
        // Non-blocking in both directions. A blocking `write(2)` to a replica
        // whose program stopped reading parks in the kernel once about 1 KiB
        // is queued, and `close()` cannot end it: Darwin's `close` would sleep
        // on that call, so `GuardedDescriptor` defers. The reader waits for
        // readability and the writer for room, both on the close wakeup, so a
        // closed pane never leaves either parked. The child opens the replica
        // blocking, as a terminal is meant to be.
        let primary = posix_openpt(O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard primary >= 0 else { throw .openFailed(code: errno) }
        // So no other child this process starts (a `Process`, another session)
        // inherits the primary side.
        _ = fcntl(primary, F_SETFD, FD_CLOEXEC)

        guard grantpt(primary) == 0, unlockpt(primary) == 0 else {
            let code = errno
            Darwin.close(primary)
            throw .openFailed(code: code)
        }

        var name = [CChar](repeating: 0, count: Int(PATH_MAX))
        let named = ptsname_r(primary, &name, name.count)
        guard named == 0 else {
            let code = errno
            Darwin.close(primary)
            throw .openFailed(code: code)
        }
        let path = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }

        // We must not acquire this terminal; the child does, as session leader.
        let replica = open(path, O_RDWR | O_NOCTTY)
        guard replica >= 0 else {
            let code = errno
            Darwin.close(primary)
            throw .openFailed(code: code)
        }
        _ = fcntl(replica, F_SETFD, FD_CLOEXEC)
        return Pair(primary: primary, replica: replica, path: path)
    }

    // MARK: - I/O

    /// Whether a read would return without blocking, waiting up to
    /// `timeoutMilliseconds` (`-1`: no limit). End of file and errors count as
    /// readable — the read reports them. `.closed` after `close()`.
    public func waitUntilReadable(timeoutMilliseconds: Int32) throws(PTYError) -> Bool {
        try waitUntilReady(for: Int16(POLLIN), timeoutMilliseconds: timeoutMilliseconds, whileHolding: nil)
    }

    /// The pipe a readiness wait parks on; created on first use, and woken by
    /// `close()` so no wait on either side can outlive the pty.
    private func readinessWakeup() throws(PTYError) -> PTYCloseWakeup {
        try closeWakeup.withLock { wakeup throws(PTYError) -> PTYCloseWakeup in
            guard !descriptor.isClosed else { throw .closed }
            if let wakeup { return wakeup }
            let created = try PTYCloseWakeup()
            wakeup = created
            return created
        }
    }

    /// Waits for `events` on the primary. `whileHolding` is the caller's
    /// already-entered descriptor number, so a read or write can wait for its
    /// next byte without giving the number back; nil takes it here. Returns
    /// whether the primary has anything to report — any `revents`, so end of
    /// file and errors reach the system call that reports them — and throws
    /// `.closed` when the close wakeup wins.
    private func waitUntilReady(
        for events: Int16, timeoutMilliseconds: Int32, whileHolding held: Int32?
    ) throws(PTYError) -> Bool {
        let wakeup = try readinessWakeup()
        let wait = { (descriptorNumber: Int32) throws(PTYError) -> Bool in
            let ready = try wakeup.readEnd.withNumber { wakeFD throws(PTYError) -> Bool in
                while true {
                    var requests = (
                        pollfd(fd: descriptorNumber, events: events, revents: 0),
                        pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0))
                    wakeup.recordPoll()
                    let count = withUnsafeMutablePointer(to: &requests) {
                        $0.withMemoryRebound(to: pollfd.self, capacity: 2) {
                            poll($0, 2, timeoutMilliseconds)
                        }
                    }
                    if count >= 0 {
                        if requests.1.revents != 0 { throw .closed }
                        return requests.0.revents != 0
                    }
                    // A failing poll (ENOMEM, ...) is an I/O error, not readiness: the
                    // primary is non-blocking, so "ready" would spin on EAGAIN.
                    if errno != EINTR { throw .ioFailed(code: errno) }
                }
            }
            guard let ready else { throw .closed }
            return ready
        }
        if let held { return try wait(held) }
        let result = try descriptor.withNumber { fd throws(PTYError) -> Bool in
            try wait(fd)
        }
        guard let result else { throw .closed }
        return result
    }

    /// 0 at end of file — including Darwin's `EIO` once the replica closes.
    /// `.closed` after `close()`: the number may already be another file's.
    public func read(into buffer: UnsafeMutableRawBufferPointer) throws(PTYError) -> Int {
        guard let base = buffer.baseAddress, !buffer.isEmpty else {
            guard !descriptor.isClosed else { throw .closed }
            return 0
        }
        let result = try descriptor.withNumber { fd throws(PTYError) -> Int in
            while true {
                let count = Darwin.read(fd, base, buffer.count)
                if count >= 0 { return count }
                switch errno {
                case EINTR: continue
                case EIO: return 0
                case EAGAIN:
                    // The primary is non-blocking: wait where a blocking read
                    // would, holding the number so a close cannot recycle it.
                    _ = try waitUntilReady(
                        for: Int16(POLLIN), timeoutMilliseconds: -1, whileHolding: fd)
                case let code: throw .ioFailed(code: code)
                }
            }
        }
        guard let result else { throw .closed }
        return result
    }

    /// Reads without waiting on `EAGAIN`, returning `nil` when no bytes are
    /// ready right now, `0` at end of file (including Darwin's `EIO`), or the
    /// byte count read. Used after a ready read inside a batch drain to avoid
    /// an extra readiness `poll(2)` per chunk.
    public func readNonBlocking(into buffer: UnsafeMutableRawBufferPointer) throws(PTYError) -> Int? {
        guard let base = buffer.baseAddress, !buffer.isEmpty else {
            guard !descriptor.isClosed else { throw .closed }
            return 0
        }
        let result = try descriptor.withNumber { fd throws(PTYError) -> Int? in
            while true {
                let count = Darwin.read(fd, base, buffer.count)
                if count >= 0 { return count }
                switch errno {
                case EINTR: continue
                case EIO: return 0
                case EAGAIN: return nil
                case let code: throw .ioFailed(code: code)
                }
            }
        }
        guard let result else { throw .closed }
        return result
    }

    /// One attempt on the O_NONBLOCK primary. Never poll or retry here.
    /// Return only the committed prefix. The serial writer owns the rest
    /// and normal error handling, including EIO during a child exit.
    func tryWritingKey(_ bytes: [UInt8]) -> Int {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            return descriptor.withNumber { max(0, Darwin.write($0, base, buffer.count)) } ?? 0
        }
    }

    public func write(_ bytes: UnsafeRawBufferPointer) throws(PTYError) -> Int {
        guard let base = bytes.baseAddress, !bytes.isEmpty else {
            guard !descriptor.isClosed else { throw .closed }
            return 0
        }
        let result = try descriptor.withNumber { fd throws(PTYError) -> Int in
            while true {
                let count = Darwin.write(fd, base, bytes.count)
                if count >= 0 { return count }
                switch errno {
                case EINTR: continue
                case EAGAIN:
                    // The terminal's input buffer is full: wait for the child
                    // to read, or for `close()` to end the write at once.
                    _ = try waitUntilReady(
                        for: Int16(POLLOUT), timeoutMilliseconds: -1, whileHolding: fd)
                case let code: throw .ioFailed(code: code)
                }
            }
        }
        guard let result else { throw .closed }
        return result
    }

    // MARK: - Window size

    /// The kernel raises `SIGWINCH` on the foreground group.
    public func resize(to size: TerminalSize) throws(PTYError) {
        var windowSize = size.winsize
        let code = descriptor.withNumber { fd -> Int32 in
            while ioctl(fd, TIOCSWINSZ, &windowSize) != 0 { if errno != EINTR { return errno } }
            return 0
        }
        guard let code else { throw .closed }
        guard code == 0 else { throw .resizeFailed(code: code) }
    }

    public func size() throws(PTYError) -> TerminalSize {
        var windowSize = Darwin.winsize()
        let code = descriptor.withNumber { fd -> Int32 in
            while ioctl(fd, TIOCGWINSZ, &windowSize) != 0 { if errno != EINTR { return errno } }
            return 0
        }
        guard let code else { throw .closed }
        guard code == 0 else { throw .resizeFailed(code: code) }
        return TerminalSize(windowSize)
    }

}

// MARK: - Child lifecycle

extension PTY {

    public var exitStatus: ProcessExit? { state.withLock { $0.exit } }

    /// "Is anything running?" without shell integration: a job gets its own
    /// group and the terminal, so a foreground group that is not the shell is a
    /// command. `nil` once the child exited or the descriptor closed.
    public var foregroundProcessGroup: pid_t? {
        let group = descriptor.withNumber { tcgetpgrp($0) } ?? -1
        return group > 0 ? group : nil
    }

    /// The terminal's foreground group is the child's own — the shell is
    /// waiting at its prompt, not a job it started. Read from the kernel, so
    /// no output can forge it, unlike the OSC 133 state. False when unknown.
    public var isChildInForeground: Bool { foregroundProcessGroup == processIdentifier }

    public var hasForegroundJob: Bool {
        guard let group = foregroundProcessGroup else { return false }
        return group != processIdentifier
    }

    /// `nil` for the shell itself, or when unreadable.
    public var foregroundProcessName: String? {
        guard let group = foregroundProcessGroup, group != processIdentifier else { return nil }
        return Self.processName(ofGroup: group)
    }

    /// Unlike `foregroundProcessName`, includes the shell: a title bar says
    /// "zsh"; a close confirmation must not.
    public var activeProcessName: String? {
        guard let group = foregroundProcessGroup else { return nil }
        return Self.processName(ofGroup: group)
    }

    /// An interpreter's script or module, read from the foreground leader.
    /// Absent for unreadable processes and native executables.
    public var activeProcessEntryPoint: String? {
        guard let group = foregroundProcessGroup, let name = Self.processName(of: group) else { return nil }
        return ProcessEntryPoint.read(pid: group, process: name)
    }

    /// The group leader's name, else a live member's: in `seq 1 500 | less`
    /// the leader is `seq`, gone at once while `less` holds the terminal, and
    /// a nameless foreground job read as "remote?" in the title.
    private static func processName(ofGroup group: pid_t) -> String? {
        if let name = processName(of: group) { return name }
        // The last listed is the newest — the pipeline's reader, usually.
        for member in members(ofGroup: group).reversed() {
            if let name = processName(of: member) { return name }
        }
        return nil
    }

    /// Trusts the length `proc_name` returns; `String(cString:)` on `[CChar]`
    /// is deprecated.
    static func processName(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let bytes = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
        let name = String(decoding: bytes, as: UTF8.self)
        guard !name.isEmpty else { return nil }
        return VersionedExecutable.resolve(pid: pid, name: name) ?? name
    }

    /// From the kernel (`proc_pidinfo`): stock macOS zsh emits OSC 7 only for
    /// Terminal.app, and this cannot be spoofed by output. Not cached — the
    /// caller decides how often the syscall is worth it.
    public var currentWorkingDirectory: String? {
        guard let group = foregroundProcessGroup else { return nil }
        return Self.workingDirectory(of: group)
    }

    /// `reported` — an OSC 7 path — when the kernel puts the shell or the
    /// foreground job there; otherwise the shell's own directory. The report
    /// is program output: `cat` of a file, or a remote shell that names no
    /// host, sent one for a directory nobody is in, and new tabs, restore and
    /// directory history took it for where the shell stood. `nil` once the
    /// child has exited, since its id may belong to another process by then.
    ///
    /// Strings only: a `stat` or `realpath` of a path the output named can
    /// block on a mount that stopped answering. A symlinked directory reads
    /// as its real path, which is the same directory.
    public func confirmedWorkingDirectory(_ reported: String) -> String? {
        guard exitStatus == nil else { return nil }
        let shell = Self.workingDirectory(of: processIdentifier)
        var places = [shell]
        if let group = foregroundProcessGroup, group != processIdentifier {
            places.append(Self.workingDirectory(of: group))
        }
        if places.contains(where: { $0.map { Self.isSamePlace(reported, kernel: $0) } == true }) {
            return reported
        }
        return shell
    }

    /// Whether a reported path is the kernel's, as macOS spells it: `/tmp`,
    /// `/var` and `/etc` are links into `/private`, and the kernel names the
    /// real place while a shell's `$PWD` keeps the link.
    static func isSamePlace(_ reported: String, kernel: String) -> Bool {
        var path = reported
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return kernel == path || kernel == "/private" + path
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else {
            return nil
        }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            return String(cString: base.assumingMemoryBound(to: CChar.self))
        }
        guard let path, !path.isEmpty else { return nil }
        return path
    }

    /// To the group — the shell's children are what the user wants stopped
    /// (`SECURITY.md` §4.4). Refused once reaped: the id may be recycled.
    @discardableResult
    public func signalProcessGroup(_ signal: Int32) -> Bool {
        state.withLock { state in
            // A reaper owns the pid until it publishes the exit. Never signal
            // across waitpid: the kernel may already have recycled that id.
            guard state.exit == nil, !state.isReaping else { return false }
            return kill(-processIdentifier, signal) == 0
        }
    }

    /// What typing `^C` does when the line discipline has `ISIG`: `SIGINT`
    /// to the foreground group, delivered now rather than queued behind a
    /// write a child that stopped reading has blocked. False, sending
    /// nothing, when `ISIG` is off (a raw-mode program reads `^C` as input)
    /// or the terminal cannot answer.
    public func interruptForegroundGroupIfSignalsEnabled() -> Bool {
        return state.withLock { state in
            guard state.exit == nil, !state.isReaping else { return false }
            let group: pid_t? = descriptor.withNumber { fd -> pid_t? in
                var attributes = termios()
                guard tcgetattr(fd, &attributes) == 0, attributes.c_lflag & tcflag_t(ISIG) != 0
                else { return nil }
                let group = tcgetpgrp(fd)
                return group > 0 ? group : nil
            } ?? nil
            guard let group else { return false }
            return kill(-group, SIGINT) == 0
        }
    }

    /// The line discipline has neither `ICANON` nor `ECHO`: a program has put
    /// the terminal in raw mode. `ssh` does this once the server has given it
    /// a terminal — after authentication, never while it asks for a password,
    /// which turns echo off but keeps the line editing. False once exited or
    /// when the terminal cannot answer.
    public var isInRawMode: Bool {
        guard state.withLock({ $0.exit == nil }) else { return false }
        return descriptor.withNumber { fd -> Bool in
            var attributes = termios()
            guard tcgetattr(fd, &attributes) == 0 else { return false }
            return attributes.c_lflag & tcflag_t(ICANON | ECHO) == 0
        } ?? false
    }

    @discardableResult
    public func terminate() -> Bool {
        signalProcessGroup(SIGHUP)
    }

    /// `nil` on timeout. For tests and teardown.
    @discardableResult
    public func waitForExit(timeout: Duration = .seconds(10)) -> ProcessExit? {
        if exited.wait(timeout: .now() + timeout.dispatchInterval) == .success {
            return exitStatus
        }
        return reap(blocking: false)
    }

    /// Tests hold the otherwise tiny waitpid-to-publication window open.
    var beforeExitPublication: (@Sendable () -> Void)? {
        get { state.withLock { $0.beforeExitPublication } }
        set { state.withLock { $0.beforeExitPublication = newValue } }
    }

    @discardableResult
    private func reap(blocking: Bool) -> ProcessExit? {
        let claimed = state.withLock { state -> Bool in
            guard state.exit == nil, !state.isReaping else { return false }
            state.isReaping = true
            return true
        }
        guard claimed else { return exitStatus }

        var status: Int32 = 0
        let options = blocking ? 0 : WNOHANG
        var reaped: pid_t
        repeat {
            reaped = waitpid(processIdentifier, &status, options)
        } while reaped < 0 && errno == EINTR
        guard reaped == processIdentifier else {
            state.withLock { $0.isReaping = false }
            return nil
        }

        state.withLock { $0.beforeExitPublication }?()
        let exit = ProcessExit(waitpidStatus: status)
        state.withLock {
            $0.exit = exit
            $0.isReaping = false
        }
        exited.leave()
        exitSource.cancel()
        terminationHandler?(exit)
        return exit
    }

    /// Idempotent, and never waits. The child sees EOF; `terminate()` first to
    /// also hang up. A system call in the kernel on another thread keeps the
    /// descriptor until it returns — so it can never reach a recycled number —
    /// and the last one out closes it. A read or write parked in a readiness
    /// wait is woken here and fails with `.closed` at once, so closing a pane
    /// releases the reader, the writer and the descriptor rather than waiting
    /// for the child that stopped reading.
    public func close() {
        guard descriptor.close() else { return }
        closeWakeup.withLock { $0?.signalAndClose() }
    }
}
