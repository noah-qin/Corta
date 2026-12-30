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

extension RemoteEditCoordinator {
    func hasDecision(_ id: String) -> Bool {
        pendingUploads.contains { $0.id == id } || pendingConflicts.contains { $0.id == id }
            || uploadsInFlight.contains(id) || approvedSnapshots[id] != nil
    }

    func protects(_ id: String) -> Bool {
        launchedEditors.contains(id) || watches[id] != nil || pendingChecks[id] != nil
            || digestChecks[id] != nil || hasDecision(id)
    }
}

/// Compare the inode and both timestamps at nanosecond precision, even when
/// an editor restores the old mtime or saves by replacing the file.
nonisolated struct CopyStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let bytes: Int64
    let modified: Int
    let nanos: Int
    let changed: Int
    let changeNanos: Int
    let writable: Bool

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    init?(_ info: stat) {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == getuid() else { return nil }
        device = info.st_dev
        inode = info.st_ino
        bytes = info.st_size
        modified = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changeNanos = info.st_ctimespec.tv_nsec
        writable = info.st_mode & 0o200 != 0 && info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0
    }

    static func directory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid()
    }
}

extension RemoteEditStore {
    nonisolated struct Candidate: Sendable {
        let copy: RemoteCopy
        let stamp: CopyStamp
    }

    nonisolated struct Inventory: Sendable {
        var count = 0
        var bytes: Int64? = 0
        var review: [RemoteCopy] = []
        var pending: Int { review.count }
        var eligible: [Candidate] = []
        var estimated: Int64 { eligible.reduce(0) { $0 + $1.stamp.bytes } }
    }

    nonisolated struct Removed: Sendable {
        var count = 0
        var bytes: Int64 = 0
        var skipped = 0
    }

    func beginOpening(_ id: String) {
        opening[id, default: 0] += 1
        revision += 1
    }

    func endOpening(_ id: String) {
        if opening[id] == 1 { opening[id] = nil } else { opening[id]? -= 1 }
        revision += 1
    }

    private func idle(_ copy: RemoteCopy) -> Bool {
        copies[copy.id] == copy && opening[copy.id] == nil && coordinator?.protects(copy.id) != true
    }

    /// A nil answer is unavailable or invalidated, never an empty store.
    func inventory(afterInspection: (() async -> Void)? = nil) async -> Inventory? {
        await inspectCopies(project: nil, afterInspection: afterInspection)?.inventory
    }

    /// Same ceiling as retention hashing: a larger copy stays unverified
    /// instead of reading the whole file on the review path.
    nonisolated static let reviewByteLimit = 256 * 1024 * 1024

    /// Only inspect this host and project. Return no cleanup candidates
    /// to the review UI. Unknown inventory must never read as zero copies.
    func reviewProject(
        _ project: RemoteProject, afterInspection: (() async -> Void)? = nil,
        limit: Int = RemoteEditStore.reviewByteLimit
    ) async -> [RemoteProjectCopy]? {
        guard (try? project.checked()) != nil else { return nil }
        return await inspectCopies(
            project: project, afterInspection: afterInspection, limit: limit)?.items
    }

    /// Offline review runs entirely off `@MainActor`, reads `manifest.json`
    /// once without consuming startup prefetch, and enforces one total budget.
    @concurrent
    static func reviewOffline(
        _ project: RemoteProject, rootURL: URL, limit: Int = RemoteEditStore.reviewByteLimit
    ) async -> [RemoteProjectCopy]? {
        guard (try? project.checked()) != nil else { return nil }
        let manifestURL = rootURL.appendingPathComponent("manifest.json")
        let stamp = CopyStamp(manifestURL)
        let stored: [RemoteCopy]
        switch Self.read(manifestURL, inspecting: true) {
        case .nothing:
            guard stamp == CopyStamp(manifestURL) else { return nil }
            return []
        case .copies(let list):
            stored = list
        case .newer, .unreadable:
            return nil
        }
        let prefix = rootURL.standardized.path + "/"
        let filtered = stored.filter {
            rootURL.appendingPathComponent($0.localFile).standardized.path.hasPrefix(prefix)
                && project.contains(host: $0.host, path: $0.remotePath)
        }
        guard let reviewed = await inspectProjectBatch(filtered, root: rootURL, limit: limit),
            !Task.isCancelled, stamp == CopyStamp(manifestURL) else { return nil }
        let items = reviewed.map { copy, scan in
            RemoteProjectCopy(
                id: copy.id, path: copy.remotePath, content: scan.content, conflict: false,
                awaitingApproval: false, inUse: scan.inUse, transferring: false,
                file: scan.stamp.map { .init(root: rootURL,
                    url: rootURL.appendingPathComponent(copy.localFile), stamp: $0) })
        }
        return items.sorted {
            if $0.needsReview != $1.needsReview { return $0.needsReview }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    @concurrent
    private static func inspectProjectBatch(
        _ copies: [RemoteCopy], root: URL, limit: Int
    ) async -> [(RemoteCopy, Inspection)]? {
        var remaining = limit
        var reviewed: [(RemoteCopy, Inspection)] = []
        for copy in copies {
            guard !Task.isCancelled else { return nil }
            let scan = await inspect(copy, root: root, limit: max(0, remaining), compareContent: true)
            remaining = max(0, remaining - scan.read)
            if !scan.missing { reviewed.append((copy, scan)) }
        }
        return reviewed
    }

    private func inspectCopies(
        project: RemoteProject?, afterInspection: (() async -> Void)?, limit: Int = .max
    ) async -> (inventory: Inventory, items: [RemoteProjectCopy])? {
        await finishMaintenance()
        await finishManifestWrites()
        await retryManifestRead()
        let start = revision
        let manifest = CopyStamp(manifestURL)
        guard !cleaning, !preservesNewerManifest, manifestReadError == nil, manifestWriteError == nil,
            await Self.matches(manifestURL, records: copies) else { return nil }
        if let project, afterInspection == nil {
            let filtered = copies.values.filter { project.contains(host: $0.host, path: $0.remotePath) }
            guard let reviewed = await Self.inspectProjectBatch(filtered, root: rootURL, limit: limit),
                start == revision, !cleaning, !Task.isCancelled, manifest == CopyStamp(manifestURL)
            else { return nil }
            return (Inventory(), sortedItems(reviewed))
        }
        var result = Inventory()
        var reviewed: [(RemoteCopy, Inspection)] = []
        var remaining = limit
        for copy in copies.values {
            guard !Task.isCancelled, start == revision else { return nil }
            if let project, !project.contains(host: copy.host, path: copy.remotePath) { continue }
            let scan = await Self.inspect(
                copy, root: rootURL, limit: project == nil ? .max : max(0, remaining),
                compareContent: project != nil)
            if project != nil { remaining = max(0, remaining - scan.read) }
            await afterInspection?()
            if scan.missing { continue }
            if project != nil {
                reviewed.append((copy, scan))
                continue
            }
            include(copy, scan: scan, in: &result)
        }
        guard start == revision, !cleaning, !Task.isCancelled, manifest == CopyStamp(manifestURL)
        else { return nil }
        result.eligible.removeAll { !idle($0.copy) }
        return (result, sortedItems(reviewed))
    }

    private func sortedItems(_ reviewed: [(RemoteCopy, Inspection)]) -> [RemoteProjectCopy] {
        let items = reviewed.map { projectCopy($0.0, scan: $0.1) }
        return items.sorted {
            if $0.needsReview != $1.needsReview { return $0.needsReview }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }

    private func include(_ copy: RemoteCopy, scan: Inspection, in result: inout Inventory) {
        result.count += 1
        if let stamp = scan.stamp {
            result.bytes? += stamp.bytes
        } else {
            result.bytes = nil
        }
        if !scan.matches || coordinator?.hasDecision(copy.id) == true { result.review.append(copy) }
        if let candidate = scan.candidate, idle(copy) { result.eligible.append(candidate) }
    }

    func clean(_ preview: Inventory) async -> Removed {
        await finishMaintenance()
        var removed = Removed(skipped: preview.eligible.count)
        guard !cleaning else { return removed }
        cleaning = true
        defer { cleaning = false }
        for candidate in preview.eligible {
            if Task.isCancelled { break }
            let copy = candidate.copy
            guard idle(copy) else { continue }
            let start = revision
            let scan = await Self.inspect(copy, root: rootURL)
            guard start == revision, scan.candidate?.stamp == candidate.stamp,
                await commit(candidate) else { continue }
            removed.count += 1
            removed.bytes += candidate.stamp.bytes
            removed.skipped -= 1
        }
        return removed
    }

    /// Maintenance hashes each candidate just once, charging even interrupted reads.
    func pruneStaleCopies(now: Date = Date(), candidates: [RemoteCopy]? = nil) async {
        guard !cleaning else { return }
        cleaning = true
        defer { cleaning = false }
        var remaining = 256 * 1024 * 1024
        for copy in (candidates ?? Array(copies.values)).prefix(32) {
            guard !Task.isCancelled, remaining > 0 else { break }
            guard idle(copy) else { continue }
            let start = revision
            let scan = await Self.inspect(copy, root: rootURL, now: now, limit: remaining)
            remaining -= scan.read
            guard start == revision, let candidate = scan.candidate else { continue }
            _ = await commit(candidate)
        }
    }

    nonisolated struct Inspection {
        var missing = false
        var stamp: CopyStamp?
        var matches = false
        var content = RemoteProjectCopy.Content.unverified
        var inUse = false
        var read = 0
        var candidate: Candidate?
    }

    @concurrent
    private static func inspect(
        _ copy: RemoteCopy, root: URL, now: Date? = nil, limit: Int = .max, compareContent: Bool = false
    ) async -> Inspection {
        let url = root.appendingPathComponent(copy.localFile)
        var result = Inspection()
        guard copy.localFile == localRelativePath(host: copy.host, remotePath: copy.remotePath),
            CopyStamp.directory(root) else { return result }
        result = metadata(url)
        guard let stamp = result.stamp, contains(url, in: root) else { return result }
        if compareContent {
            guard stamp.bytes <= limit else {
                result.content = .unverified
                return result
            }
            let status = projectStatus(copy, url: url, stamp: stamp, limit: limit)
            result.content = status.content
            result.read = status.bytesRead
            result.inUse = !unused(url)
            return result
        }
        if let now, now.timeIntervalSince(max(copy.lastOpenedAt, Date(timeIntervalSince1970: Double(stamp.modified))))
            <= retention { return result }
        guard let digest = copy.remoteDigest, digest == copy.approvedDigest, stamp.bytes <= limit,
            !Task.isCancelled else { return result }
        guard let hash = digestFile(url, stamp: stamp, limit: limit) else { return result }
        result.read = hash.bytesRead
        guard let local = hash.digest, CopyStamp(url) == stamp else { return result }
        guard local == digest else { return result }
        result.matches = true
        if stamp.writable, unused(url) { result.candidate = Candidate(copy: copy, stamp: stamp) }
        return result
    }

    nonisolated private static func projectStatus(
        _ copy: RemoteCopy, url: URL, stamp: CopyStamp, limit: Int
    ) -> (content: RemoteProjectCopy.Content, bytesRead: Int) {
        guard !Task.isCancelled, stamp.bytes <= limit, let baseline = copy.remoteDigest,
            baseline.utf8.count == 64,
            baseline.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            let hashed = digestFile(url, stamp: stamp, limit: limit)
        else { return (.unverified, 0) }
        guard let local = hashed.digest, CopyStamp(url) == stamp else { return (.unverified, hashed.bytesRead) }
        if local == baseline { return (.unchanged, hashed.bytesRead) }
        return (local == copy.approvedDigest ? .dismissedChanges : .localChanges, hashed.bytesRead)
    }

    nonisolated private static func metadata(_ url: URL) -> Inspection {
        let parent = url.deletingLastPathComponent()
        for directory in [parent.deletingLastPathComponent(), parent] {
            var info = stat()
            if lstat(directory.path, &info) != 0 { return Inspection(missing: errno == ENOENT) }
            guard CopyStamp.directory(directory) else { return Inspection() }
        }
        var info = stat()
        if lstat(url.path, &info) != 0 { return Inspection(missing: errno == ENOENT) }
        return Inspection(stamp: CopyStamp(info))
    }

    nonisolated private static func digestFile(
        _ url: URL, stamp: CopyStamp, limit: Int
    ) -> (digest: String?, bytesRead: Int)? {
        var info = stat()
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, CopyStamp(info) == stamp else { return nil }
        return hashFile(FileHandle(fileDescriptor: fd), byteLimit: limit)
    }
}

extension RemoteEditStore {
    /// Inspection must leave ctime intact for the surrounding CopyStamp
    /// checks. The private-file reader tightens permissions as it reads.
    nonisolated static func inspectionData(_ url: URL) throws -> Data? {
        guard let result = PathProbe.answer(timeout: .seconds(1), {
            Result { try readSnapshot(url) }
        }) else { throw POSIXError(.ETIMEDOUT) }
        return try result.get()
    }

    private nonisolated static func readSnapshot(_ url: URL) throws -> Data? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(.EIO)
        }
        guard let stamp = CopyStamp(info), stamp.writable, stamp.bytes <= maximumManifestBytes
        else { throw POSIXError(.EINVAL) }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, CopyStamp(info) == stamp,
            let data = try FileHandle(fileDescriptor: fd).read(upToCount: maximumManifestBytes + 1),
            data.count == stamp.bytes, CopyStamp(url) == stamp else { throw POSIXError(.EIO) }
        return data
    }

    @concurrent
    private static func matches(_ url: URL, records: [String: RemoteCopy]) async -> Bool {
        switch read(url, inspecting: true) {
        case .nothing: return records.isEmpty
        case .copies(let stored):
            return stored.count == records.count && stored.allSatisfy { records[$0.id] == $0 }
        case .newer, .unreadable: return false
        }
    }

    /// Stage the new private manifest before touching a copy. No suspension
    /// between final actor checks and the reversible manifest exchange.
    private func commit(_ candidate: Candidate) async -> Bool {
        let start = revision
        await finishManifestWrites()
        let copy = candidate.copy
        let url = localURL(for: copy)
        let temporary = rootURL.appendingPathComponent(".manifest.json.\(UUID().uuidString)")
        guard !preservesNewerManifest, manifestReadError == nil, manifestWriteError == nil,
            let stamp = CopyStamp(manifestURL), stamp.writable,
            await Self.matches(manifestURL, records: copies),
            await Self.prepare(temporary, removing: copy.id, from: copies, file: url) else { return false }
        var keepBackup = false
        defer { if !keepBackup { unlink(temporary.path) } }
        guard !Task.isCancelled, start == revision, idle(copy), CopyStamp(manifestURL) == stamp,
            CopyStamp(url) == candidate.stamp, Self.safeParent(url, root: rootURL),
            renamex_np(temporary.path, manifestURL.path, UInt32(RENAME_SWAP)) == 0 else { return false }
        guard Self.retire(url, stamp: candidate.stamp) else {
            if renamex_np(temporary.path, manifestURL.path, UInt32(RENAME_SWAP)) != 0 {
                keepBackup = true
                recordRollbackFailure()
            }
            return false
        }
        finishRemoval(copy.id)
        let parent = url.deletingLastPathComponent()
        if rmdir(parent.path) == 0 { rmdir(parent.deletingLastPathComponent().path) }
        return true
    }

    nonisolated private static func safeParent(_ url: URL, root: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        return CopyStamp.directory(root) && CopyStamp.directory(parent.deletingLastPathComponent())
            && CopyStamp.directory(parent) && contains(url, in: root)
    }

    /// Move exclusively within the pinned directory, then check the moved
    /// inode before unlinking. A save at the original name stays untouched.
    nonisolated private static func retire(_ url: URL, stamp: CopyStamp) -> Bool {
        let parent = open(url.deletingLastPathComponent().path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        let name = url.lastPathComponent
        let staged = ".retiring-\(UUID().uuidString)"
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, CopyStamp(info) == stamp,
            renameatx_np(parent, name, parent, staged, UInt32(RENAME_EXCL)) == 0 else { return false }
        guard fstatat(parent, staged, &info, AT_SYMLINK_NOFOLLOW) == 0, let moved = CopyStamp(info),
            stamp.device == moved.device, stamp.inode == moved.inode, stamp.bytes == moved.bytes,
            stamp.modified == moved.modified, stamp.nanos == moved.nanos, unlinkat(parent, staged, 0) == 0
        else {
            renameatx_np(parent, staged, parent, name, UInt32(RENAME_EXCL))
            return false
        }
        return true
    }

    @concurrent
    private static func prepare(
        _ temporary: URL, removing id: String, from records: [String: RemoteCopy], file: URL
    ) async -> Bool {
        let persisted = Persisted(version: Persisted.currentVersion, copies: records.values.filter { $0.id != id })
        do {
            try PrivateFile.writeExclusively(JSONEncoder().encode(persisted), at: temporary)
            guard unused(file) else { unlink(temporary.path); return false }
            return true
        } catch { return false }
    }

    nonisolated private static func unused(_ url: URL) -> Bool {
        var pid: pid_t = 0
        return proc_listpidspath(
            UInt32(PROC_ALL_PIDS), 0, url.path, 0, &pid, Int32(MemoryLayout<pid_t>.size)) == 0
    }
}
