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

extension SimulatorRecordings {
    /// The recorder may keep writing while a stop request travels to the device.
    /// Remember only bytes confirmed on the original file while reading was allowed.
    /// A muxer's ready signal or a wall-clock estimate is not evidence of a frame.
    @MainActor
    final class CaptureAccess {
        typealias Instant = ContinuousClock.Instant
        let registered = Instant.now
        private(set) var until: Instant
        private var ended: Instant?
        private var observed: Instant?
        private(set) var identity: String?
        private var size = 0
        private var watching: Task<Void, Never>?
        private var retry: Task<Void, Error>?
        var protected = false
        var removedRemote = false

        init(until: Instant) { self.until = until }

        var isRevoked: Bool { until <= .now }
        var needsProtection: Bool { !protected && until <= (ended ?? .now) }
        var confirmedBytes: Int {
            guard let observed, observed < until else { return 0 }
            return size
        }

        func observe(identity: String, bytes: Int, at now: Instant = .now) {
            guard now < until, ended == nil else { return }
            if self.identity == nil { self.identity = identity }
            guard self.identity == identity, bytes >= size else {
                revoke(at: observed ?? now)
                return
            }
            observed = now
            size = bytes
        }

        func revoke(at time: Instant) {
            until = min(until, time)
            watching?.cancel()
            retry?.cancel()
        }

        /// Sealing the first attempt ends the recording clock. It does not
        /// authorize another download after the original CLI grant expires.
        func waitForRetry(_ task: Task<Void, Error>) async throws {
            retry = task
            let deadline = until
            let expiry = Task {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                task.cancel()
            }
            defer {
                expiry.cancel()
                retry = nil
            }
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }

        func seal(at time: Instant = .now) {
            if ended == nil { ended = time }
            watching?.cancel()
            watching = nil
        }

        func observeLocal(_ file: URL) {
            guard let stamp = Self.localStamp(file) else { return }
            observe(identity: stamp.identity, bytes: stamp.bytes)
        }

        static func localStamp(_ file: URL) -> (identity: String, bytes: Int)? {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_nlink == 1, info.st_size >= 0 else { return nil }
            return ("\(info.st_dev):\(info.st_ino)", Int(info.st_size))
        }

        /// A cancelled startup can return before simctl opens the movie. Only during
        /// the existing wait for the recorder, listen for creation in this session's
        /// directory. An open writer proves identity for cleanup, never sample access.
        func watchLocalWriter(_ entry: Session) -> DispatchSourceFileSystemObject? {
            let process = entry.process
            guard entry.android == nil, identity == nil, process.isRunning else { return nil }
            let file = entry.local
            let folder = file.deletingLastPathComponent()
            let directory = open(folder.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard directory >= 0 else { return nil }
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: directory, eventMask: .write, queue: .main)
            let identify = { @MainActor [weak self] in
                guard let self, identity == nil, ended == nil, let stamp = Self.localStamp(file),
                    Self.hasWriter(process, identity: stamp.identity) else { return }
                identity = stamp.identity
            }
            watcher.setCancelHandler { close(directory) }
            watcher.setEventHandler { MainActor.assumeIsolated { identify() } }
            watcher.resume()
            identify()
            return watcher
        }

        private static func recorderChild(of process: Process) -> pid_t? {
            var child: pid_t = 0
            let parent = process.processIdentifier
            guard proc_listchildpids(parent, &child, Int32(MemoryLayout<pid_t>.size)) == 1, child > 1 else {
                return nil
            }
            func executable(_ pid: pid_t) -> String? {
                var path = [UInt8](repeating: 0, count: 4096)
                let size = proc_pidpath(pid, &path, UInt32(path.count))
                return size > 0 ? String(decoding: path.prefix(Int(size)), as: UTF8.self) : nil
            }
            guard let path = executable(child), path.hasSuffix("/usr/bin/simctl") || path == executable(parent)
            else { return nil }
            return child
        }

        /// The bundled recording helper owns one direct simctl child. Neither
        /// a matching path nor a read-only handle establishes ownership.
        private static func hasWriter(_ process: Process, identity: String) -> Bool {
            guard process.isRunning else { return false }
            let helper = process.processIdentifier
            for pid in [helper, recorderChild(of: process)].compactMap({ $0 }) {
                var files = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
                let count = files.withUnsafeMutableBytes {
                    proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
                }
                guard count > 0 else { continue }
                let handles = files.prefix(Int(count) / MemoryLayout<proc_fdinfo>.stride)
                for handle in handles where handle.proc_fdtype == PROX_FDTYPE_VNODE {
                    var info = vnode_fdinfo()
                    let size = Int32(MemoryLayout<vnode_fdinfo>.size)
                    guard proc_pidfdinfo(pid, handle.proc_fd, PROC_PIDFDVNODEINFO, &info, size) == size,
                        info.pfi.fi_openflags & UInt32(FWRITE) != 0 else { continue }
                    let node = info.pvi.vi_stat
                    if identity == "\(Int32(bitPattern: node.vst_dev)):\(node.vst_ino)" { return process.isRunning }
                }
            }
            return false
        }

        func observe(_ entry: Session) {
            guard !isRevoked else { return }
            watching = Task { [weak self, weak entry] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                    guard let self, let entry, !isRevoked, ended == nil, entry.process.isRunning else { return }
                    if let android = entry.android {
                        if let stamp = try? await android.stamp(), !Task.isCancelled {
                            observe(identity: stamp.identity, bytes: stamp.bytes)
                        }
                    } else {
                        observeLocal(entry.local)
                    }
                }
            }
        }
    }

    func monitor(_ entry: Session, id: String) {
        entry.access?.observe(entry)
        let limit = ContinuousClock.now.advanced(by: .seconds(170))
        let stopAt = min(limit, entry.access?.until ?? limit)
        entry.timer = Task { [weak self, weak entry] in
            do { try await Task.sleep(until: stopAt, clock: .continuous) } catch { return }
            guard let entry, self?.sessions[id] === entry else { return }
            _ = try? await self?.finish(id, owner: entry.owner)
        }
    }

    func waitForStartup(_ entry: Session, udid: String) async throws {
        if let android = entry.android {
            // A pane may disappear during launch. Still wait for a signalable
            // recorder before finalizing it, even if the caller was cancelled.
            let ready = Task { try await android.stamp(waitForOutput: true) }
            if let stamp = try? await ready.value {
                entry.androidFileID = stamp.identity
                entry.access?.observe(identity: stamp.identity, bytes: stamp.bytes)
                entry.androidReady = .now
            } else if entry.process.isRunning {
                entry.state = "recording"
                _ = try await finish(udid, owner: entry.owner)
                throw CortaIPCError(code: "RECORD_FAILED", message: "Android recorder did not become ready.")
            }
        } else {
            try? await Task.sleep(for: .milliseconds(500))
            entry.access?.observeLocal(entry.local)
        }
    }

    func withdrawCapture(pane: String? = nil, at time: ContinuousClock.Instant = .now) {
        for (id, entry) in sessions {
            if let pane, pane != entry.owner { continue }
            guard let access = entry.access, access.registered <= time else { continue }
            access.revoke(at: time)
            if entry.state == "starting" { entry.stopRequested = true }
            if entry.state == "recording" {
                Task {
                    guard sessions[id] === entry, entry.state == "recording" else { return }
                    _ = try? await finish(id, owner: entry.owner)
                }
            }
        }
    }

    /// Protect the private recovery file before attempting publication. A conflict at
    /// the requested destination can then be retried without touching the raw movie.
    func protectCapture(_ entry: Session, access: CaptureAccess) async throws {
        guard !entry.process.isRunning, access.confirmedBytes > 0 else { throw CancellationError() }
        let folder = entry.local.deletingLastPathComponent()
        let safe = folder.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { if !access.protected { _ = unlink(safe.path) } }
        if let android = entry.android {
            try await android.verifyDevice()
            let stamp = try await android.stamp()
            guard stamp.identity == entry.androidFileID, stamp.identity == access.identity,
                stamp.bytes >= access.confirmedBytes else { throw CancellationError() }
            try Self.validateSize(stamp.bytes)
            let raw = folder.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { _ = unlink(raw.path) }
            try await android.pull(to: raw, expecting: stamp)
            try await android.removePublishedCopy(stamp)
            access.removedRemote = true
            try await Self.copyAuthorizedSamples(raw, through: access.confirmedBytes, to: safe)
        } else {
            let before = CaptureAccess.localStamp(entry.local)
            guard let before, before.identity == access.identity,
                before.bytes >= access.confirmedBytes else { throw CancellationError() }
            try await Self.copyAuthorizedSamples(entry.local, through: access.confirmedBytes, to: safe)
            guard CaptureAccess.localStamp(entry.local)?.identity == before.identity,
                unlink(entry.local.path) == 0 else { throw CancellationError() }
        }
        entry.local = safe
        access.protected = true
    }

    /// No verified prefix exists. Never return an unsafe recovery path or offer
    /// to publish the unfiltered file on a later grant.
    func discardUnverified(_ entry: Session, id: String) async -> CortaIPCError {
        var clean = false
        if let access = entry.access, !entry.process.isRunning {
            access.seal()
            if let android = entry.android {
                clean = access.removedRemote
                if !clean, (try? await android.verifyDevice()) != nil,
                    let stamp = try? await android.stamp(), stamp.identity == entry.androidFileID {
                    clean = (try? await android.removePublishedCopy(stamp)) != nil
                }
            } else if let stamp = CaptureAccess.localStamp(entry.local), stamp.identity == access.identity {
                clean = unlink(entry.local.path) == 0
            }
        }
        let explanation = clean
            ? "Capture access ended. No complete authorized video could be verified. No recording was saved."
            : "Capture access ended. No recording was exported. Recorder cleanup could not be confirmed."
        let failure = CortaIPCError(code: "RECORD_CAPTURE_REVOKED", message: explanation)
        complete(entry, id: id, failure: failure)
        if !entry.process.isRunning {
            _ = rmdir(entry.local.deletingLastPathComponent().path)
        }
        return failure
    }
}
