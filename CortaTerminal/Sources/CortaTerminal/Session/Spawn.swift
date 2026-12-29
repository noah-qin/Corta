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
import Foundation

/// Launches a child on a pty replica by `posix_spawn`ing `corta-exec`, which
/// adds `TIOCSCTTY` (`posix_spawn` cannot express it) and `execve`s the shell.
///
/// Not `fork()`: in a multithreaded Cocoa process a forked child is only as
/// safe as the locks other threads hold at that instant, and it was killed
/// ~8% of the time even fully serialized (`DESIGN.md` §7.2).
enum Spawn {
    /// What the child runs, and where.
    struct Command {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        /// Absolute, or `nil` to inherit ours.
        var workingDirectory: String?
        var resolvedDirectory: ResolvedDirectory?
    }

    /// - Parameters:
    ///   - parentReplica: the caller's reference, used for the initial size;
    ///     closed here the instant `corta-exec` has its own.
    static func child(
        _ command: Command, replicaPath: String, parentReplica: Int32
    ) throws(PTYError) -> pid_t {
        // Early-throw paths; the real close site disarms it.
        var parentReplicaClosed = false
        defer { if !parentReplicaClosed { close(parentReplica) } }

        guard command.executable.hasPrefix("/") else { throw .executablePathNotAbsolute }

        guard let helperPath = locateHelperExecutable() else {
            throw .spawnFailed(code: ENOENT)
        }

        // `posix_spawn` only reports launching `corta-exec`; this reports its
        // `execve` of the target.
        var errorPipe: [Int32] = [0, 0]
        guard pipe(&errorPipe) == 0 else { throw .spawnFailed(code: errno) }
        let readEnd = errorPipe[0]
        let writeEnd = errorPipe[1]
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        // Closed by `execve` succeeding — the parent's "it worked".
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)

        let pid: pid_t
        do throws(PTYError) {
            pid = try launchHelper(helperPath, statusPipe: writeEnd, command: command, replicaPath: replicaPath)
        } catch {
            close(readEnd)
            close(writeEnd)
            throw error
        }

        // The spawn actions have opened the replica. Keep the helper
        // suspended until our initial-size reference is gone. Otherwise
        // a fast command can write and close first, and Darwin discards
        // unread output on the last close by the primary's holder.
        close(parentReplica)
        parentReplicaClosed = true
        close(writeEnd)
        defer { close(readEnd) }
        guard kill(pid, SIGCONT) == 0 else {
            let code = errno
            Self.reapFailedChild(pid)
            throw .spawnFailed(code: code)
        }
        // Bounded: the UI calls this synchronously.
        let status = Self.readHelperStatus(
            from: readEnd,
            deadline: SuspendingClock.now + Self.helperHandshakeTimeout
        )
        let failure: Int32
        switch status {
        case .execSucceeded: return pid
        case .execFailed(let code), .readFailed(let code): failure = code
        case .truncated: failure = EIO
        case .timedOut: failure = ETIMEDOUT
        }
        Self.reapFailedChild(pid)
        throw .spawnFailed(code: failure)
    }

    /// `posix_spawn`s `corta-exec` on the replica with `statusPipe` as the
    /// only other descriptor it inherits, every signal at its default and a
    /// session of its own.
    private static func launchHelper(
        _ helperPath: String, statusPipe writeEnd: Int32, command: Command, replicaPath: String
    ) throws(PTYError) -> pid_t {
        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        let directory = command.resolvedDirectory
        defer { withExtendedLifetime(directory) {} }
        // Do this before assigning standard I/O, even if a caller had
        // closed one of 0, 1, or 2 before opening the directory.
        if let directory {
            guard command.workingDirectory == directory.path else { throw .spawnFailed(code: EINVAL) }
            try directory.validate()
            let result = posix_spawn_file_actions_addfchdir(&fileActions, directory.descriptor)
            guard result == 0 else { throw .spawnFailed(code: result) }
        }
        posix_spawn_file_actions_addopen(&fileActions, 0, replicaPath, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&fileActions, 0, 1)
        posix_spawn_file_actions_adddup2(&fileActions, 0, 2)
        posix_spawn_file_actions_addinherit_np(&fileActions, writeEnd)
        // The spawn fails with the `chdir` errno when the directory is gone,
        // as it did when `corta-exec` changed directory itself.
        if directory == nil, let workingDirectory = command.workingDirectory {
            let result = posix_spawn_file_actions_addchdir(&fileActions, workingDirectory)
            guard result == 0 else { throw .spawnFailed(code: result) }
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // `CLOEXEC_DEFAULT`: only the file actions' descriptors reach the
        // child — 0–2 and the inherited `writeEnd`. Without it every
        // descriptor this process opened without `FD_CLOEXEC` (a file-transfer
        // pipe, a file mid-transfer) would be the shell's too.
        let flagsResult = posix_spawnattr_setflags(
            &attributes,
            Int16(
                POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF
                    | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_START_SUSPENDED)
        )
        guard flagsResult == 0 else { throw .spawnFailed(code: flagsResult) }
        resetSignals(of: &attributes)

        var childArguments = [helperPath, String(writeEnd), command.executable]
        childArguments.append(contentsOf: command.arguments)
        let environmentLines = command.environment.map { "\($0.key)=\($0.value)" }.sorted()

        var pid: pid_t = 0
        let spawnResult = withCStringArray(childArguments) { argv in
            withCStringArray(environmentLines) { envp in
                posix_spawn(&pid, helperPath, &fileActions, &attributes, argv, envp)
            }
        }
        guard spawnResult == 0 else { throw .spawnFailed(code: spawnResult) }
        return pid
    }

    /// Generous — a false positive kills a healthy shell.
    static let helperHandshakeTimeout: Duration = .seconds(10)

    /// The helper writes its `errno` (one native-order `Int32`) on failure; on
    /// success the write end closes with no bytes.
    enum HelperStatus: Equatable {
        case execSucceeded
        case execFailed(code: Int32)
        case truncated
        case timedOut
        case readFailed(code: Int32)
    }

    static func readHelperStatus(
        from readEnd: Int32, deadline: SuspendingClock.Instant
    ) -> HelperStatus {
        var reported: Int32 = 0
        let total = MemoryLayout<Int32>.size
        var filled = 0
        while filled < total {
            let now = SuspendingClock.now
            guard now < deadline else { return .timedOut }
            let remaining = now.duration(to: deadline)
            let milliseconds = Int32(
                clamping: remaining.components.seconds * 1000
                    + remaining.components.attoseconds / 1_000_000_000_000_000)

            var descriptor = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, max(milliseconds, 1))
            if ready == 0 { return .timedOut }
            if ready < 0 {
                if errno == EINTR { continue }
                return .readFailed(code: errno)
            }

            let count = withUnsafeMutableBytes(of: &reported) { buffer in
                Darwin.read(readEnd, buffer.baseAddress! + filled, total - filled)
            }
            if count < 0 {
                if errno == EINTR { continue }
                return .readFailed(code: errno)
            }
            if count == 0 {
                return filled == 0 ? .execSucceeded : .truncated
            }
            filled += count
        }
        return .execFailed(code: reported)
    }

    /// Kill if alive, reap either way: no zombie on a failure path.
    private static func reapFailedChild(_ pid: pid_t) {
        kill(pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }

    /// Beside the image this module was loaded from (`dladdr`), not the
    /// process's executable: under `swift test` the runner `dlopen`s the
    /// `.xctest` bundle, so the process path points outside the package.
    private static func locateHelperExecutable() -> String? {
        var info = Dl_info()
        let addressInThisModule = unsafeBitCast(
            addressAnchor, to: UnsafeMutableRawPointer.self)
        guard dladdr(addressInThisModule, &info) != 0, let fname = info.dli_fname else {
            return nil
        }
        var path = String(cString: fname)
        if let resolved = realpath(path, nil) {
            path = String(cString: resolved)
            free(resolved)
        }

        return helperCandidates(forImage: path).first { access($0, X_OK) == 0 }
    }

    /// Where `corta-exec` may be for a module loaded from `path`, in order.
    ///
    /// Inside an app bundle, exactly one place: the signature covers
    /// `Contents/MacOS`, and looking anywhere else could only ever find
    /// something that should not be there. The last `.app/Contents/` in the
    /// path is the running bundle: a build kept inside another application's
    /// bundle (`Outer.app/Contents/Resources/Corta.app/...`) or under a folder
    /// whose name ends in `.app` still finds its own helper, and a hosted test
    /// bundle under `Contents/PlugIns` resolves to the app that hosts it.
    ///
    /// Outside one (a SwiftPM build's `.xctest`, `corta-bench`), a walk of at
    /// most six parents, because the helper is the build directory's sibling.
    /// A bundle under a build directory (the `.xctest`) has a `Contents` of
    /// its own, so the walk also looks in that `MacOS`.
    static func helperCandidates(forImage path: String) -> [String] {
        if let bundle = path.range(of: ".app/Contents/", options: .backwards) {
            return [String(path[..<bundle.upperBound]) + "MacOS/corta-exec"]
        }
        var candidates: [String] = []
        var directory = path
        for _ in 0..<6 {
            guard let slash = directory.lastIndex(of: "/"), slash != directory.startIndex else {
                break
            }
            directory = String(directory[directory.startIndex..<slash])
            candidates.append(directory + "/corta-exec")
            if directory.hasSuffix("/Contents") {
                candidates.append(directory + "/MacOS/corta-exec")
            }
        }
        return candidates
    }
}

/// A C function pointer, not a Swift closure (which can be a fat pointer):
/// `dladdr` needs one address inside this module.
private let addressAnchor: @convention(c) () -> Void = {}
