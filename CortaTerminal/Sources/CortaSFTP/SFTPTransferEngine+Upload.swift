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
import Foundation
import Synchronization

extension SFTPTransferEngine {
    // MARK: - Upload

    /// What identifies an upload's source while it is read: the file the
    /// descriptor names, and the size and mtime it had when it was opened.
    struct LocalSourceIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: UInt64
        let modificationSeconds: Int
        // periphery:ignore - compared by ==, which is how a changed source is caught
        let modificationNanoseconds: Int

        init(_ info: Darwin.stat) {
            device = info.st_dev
            inode = info.st_ino
            size = UInt64(clamping: info.st_size)
            modificationSeconds = Int(info.st_mtimespec.tv_sec)
            modificationNanoseconds = Int(info.st_mtimespec.tv_nsec)
        }

        /// The mtime as SFTP version 3 carries it: whole seconds.
        var sftpModificationTime: UInt32 { UInt32(clamping: modificationSeconds) }
    }

    /// What the upload stamps on the remote file besides the mtime. Kept out
    /// of `LocalSourceIdentity`: reading the source moves its atime, and a
    /// chmod while it uploads changes nothing the transfer checks.
    struct LocalSourceStamp: Sendable {
        /// The permission bits a new remote file gets: the source's, without
        /// set-id bits.
        let permissions: UInt32
        let accessTime: UInt32

        init(_ info: Darwin.stat) {
            permissions = UInt32(info.st_mode) & 0o777
            accessTime = UInt32(clamping: Int(info.st_atimespec.tv_sec))
        }
    }

    /// Which source each remote upload partial was written from, for the
    /// partials this process wrote. Every WRITE moves a real server's mtime
    /// on, so the stamp the upload set when it opened the partial is gone
    /// by the time a transport failure or a cancel interrupts it; the
    /// record is what lets the retry — or the user's next attempt, until
    /// relaunch — recognise its own partial. Across a relaunch the stamp
    /// the cleanup restores selects a candidate. Both need a byte check.
    private struct UploadResumeRecord: Sendable {
        let source: LocalSourceIdentity
        let confirmedOffset: UInt64
    }

    private static let uploadResumeRecords = Mutex<[String: UploadResumeRecord]>([:])

    func uploadOnce(_ transfer: FileTransfer, session: SFTPSession) async throws(SFTPError) -> SFTPTransferReceipt {
        let (sourcePath, progress) = (transfer.localPath, transfer.progress)
        let opened = try Self.openUploadSource(sourcePath)
        let (descriptor, source, stamp) = (opened.descriptor, opened.identity, opened.stamp)
        defer { Darwin.close(descriptor) }
        let target = try await prepareUploadTarget(transfer, opened: opened, session: session)

        let abort = AbortFlag()
        let confirmedOffset = Mutex(target.offset)
        var handleOpen = true
        do {
            let moved = try await withTaskCancellationHandler {
                try await self.pipeUpload(
                    UploadPipe(
                        handle: target.handle, descriptor: descriptor, sourcePath: sourcePath,
                        offset: target.offset, total: source.size),
                    session: session,
                    progress: { update in
                        confirmedOffset.withLock { $0 = update.completedBytes }
                        Self.uploadResumeRecords.withLock {
                            $0[target.recordKey] = UploadResumeRecord(
                                source: source, confirmedOffset: update.completedBytes)
                        }
                        progress?(update)
                    }, abort: abort)
            } onCancel: {
                abort.set()
            }
            try Self.verifySourceUnchanged(descriptor: descriptor, path: sourcePath, opened: source)
            handleOpen = false
            try await finishUpload(target, transfer: transfer, session: session)
            return SFTPTransferReceipt(
                bytesTransferred: moved, resumedFromOffset: target.offset, attempts: 0)
        } catch {
            let failure = error as? SFTPError
            if let failure, failure.isIncompleteReplacement {
                // The partial may be the only copy of the new content now;
                // the error names where both copies are.
                Self.uploadResumeRecords.withLock { $0[target.recordKey] = nil }
                throw failure
            }
            await cleanUpFailedUpload(
                FailedUpload(
                    handle: handleOpen ? target.handle : nil, partialPath: target.partialPath,
                    keep: Self.keepsPartial(transfer.partialDisposition, keepForResume: target.resolution == .resume),
                    source: source, accessTime: stamp.accessTime, recordKey: target.recordKey),
                confirmedOffset: { confirmedOffset.withLock { $0 } }, session: session)
            if let failure, !abort.isSet { throw failure }
            throw .cancelled
        }
    }

    /// Where an upload writes, once its conflict is resolved: the partial,
    /// its resume-record key, the resolution, the offset to resume from and
    /// the open handle.
    private struct UploadTarget {
        let partialPath: String
        let recordKey: String
        let resolution: ConflictResolution
        let offset: UInt64
        let handle: SFTPHandle
        /// The exact mode to set before the commit, when the filling mode is
        /// not already it; nil for a new name, which the server's umask
        /// narrows as it would any new file.
        let finalPermissions: UInt32?
    }

    /// The mode an upload leaves at its destination.
    enum UploadMode: Equatable {
        /// Replacing a file: exactly its mode, set-id bits included.
        case keep(UInt32)
        /// A new name: the source's permission bits, asked for at creation
        /// and narrowed by the server's umask — a 0777 file from a FAT
        /// volume must not land world-writable.
        case create(UInt32)

        var bits: UInt32 {
            switch self {
            case .keep(let bits), .create(let bits): bits
            }
        }
    }

    /// Resolves the conflict at `remotePath`, opens the partial and stamps
    /// it with the source's times and the mode the result must keep,
    /// recording it for a later resume.
    private func prepareUploadTarget(
        _ transfer: FileTransfer, opened: UploadSource, session: SFTPSession
    ) async throws(SFTPError) -> UploadTarget {
        let (source, stamp) = (opened.identity, opened.stamp)
        let remotePath = transfer.remotePath
        let destination = try await uploadDestination(transfer, session: session)
        let partialPath = destination.partialPath
        let destinationAttributes = destination.attributes
        let partialAttributes = destination.partial
        let recordKey = remoteClaim(partialPath)
        let resolution = try resolve(
            policy: transfer.policy,
            conflict: SFTPConflict(
                destinationExists: destinationAttributes != nil,
                partialSize: partialAttributes?.size,
                sourceSize: source.size),
            destinationPath: remotePath)

        let offset = try Self.uploadResumeOffset(
            partial: resolution == .resume ? partialAttributes : nil, path: partialPath,
            source: source, recordKey: recordKey)
        // The partial is renamed over the destination, so its mode is the
        // one the file ends with: a replaced file keeps its own (a link's
        // target's, for a link the upload replaces), a new one takes the
        // source's. While it fills it has no more for group and others than
        // the result will, plus the owner's read and write — a resume
        // reopens it for writing — and no set-id bit, which a write would
        // clear anyway.
        let linkTarget =
            destinationAttributes.map(Self.isSymbolicLink) == true
            ? try? await session.stat(path: remotePath) : nil
        let mode = Self.uploadMode(destination: destinationAttributes, linkTarget: linkTarget, stamp: stamp)
        let fillingPermissions = mode.bits & 0o777 | 0o600
        let handle = try await openUploadPartial(
            destination, offset: offset, descriptor: opened.descriptor,
            permissions: fillingPermissions, session: session)
        Self.uploadResumeRecords.withLock {
            $0[recordKey] = UploadResumeRecord(source: source, confirmedOffset: offset)
        }
        // The times alone, so a server that refuses a chmod still keeps the
        // mtime a later resume matches on.
        try? await session.fsetStat(
            handle: handle,
            attributes: SFTPAttributes(
                accessTime: stamp.accessTime, modificationTime: source.sftpModificationTime))
        var finalPermissions: UInt32?
        if case .keep(let bits) = mode {
            // A replaced file keeps its group where the server lets the
            // owner choose it — before the mode, since a chown clears set-id
            // bits — and its mode exactly, past the umask OPEN went through.
            let kept = linkTarget ?? destinationAttributes
            if let group = kept?.groupID,
                let own = try? await session.lstat(path: partialPath), let owner = own.userID,
                own.groupID != group
            {
                try? await session.fsetStat(
                    handle: handle, attributes: SFTPAttributes(userID: owner, groupID: group))
            }
            try? await session.fsetStat(handle: handle, attributes: SFTPAttributes(permissions: fillingPermissions))
            if bits != fillingPermissions { finalPermissions = bits }
        }
        return UploadTarget(
            partialPath: partialPath, recordKey: recordKey, resolution: resolution,
            offset: offset, handle: handle, finalPermissions: finalPermissions)
    }

    /// The upload's source, opened. The descriptor, not the name, is what is
    /// uploaded: its size and mtime at open are the ones the transfer is
    /// checked against.
    private struct UploadSource {
        var descriptor: Int32
        var identity: LocalSourceIdentity
        var stamp: LocalSourceStamp
    }

    /// Only a regular file: a FIFO's open waits for a writer and a device's
    /// read never ends, either of which held the transfer for good. Opened
    /// non-blocking so the open itself cannot wait, checked, then made
    /// blocking for the reads. A link is followed — the user chose it.
    private static func openUploadSource(_ path: String) throws(SFTPError) -> UploadSource {
        let descriptor = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            let code = errno
            throw .localIOFailed(operation: code == ENOENT ? "stat" : "open", code: code)
        }
        var openedStat = Darwin.stat()
        guard Darwin.fstat(descriptor, &openedStat) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw .localIOFailed(operation: "fstat", code: code)
        }
        guard openedStat.st_mode & S_IFMT == S_IFREG else {
            Darwin.close(descriptor)
            throw .localIOFailed(operation: "open", code: EINVAL)
        }
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw .localIOFailed(operation: "fcntl", code: code)
        }
        return UploadSource(
            descriptor: descriptor, identity: LocalSourceIdentity(openedStat), stamp: LocalSourceStamp(openedStat))
    }

    /// Where an upload the user chose to resume picks up: the remote partial
    /// recorded the local source's mtime in its own when the interrupted
    /// upload was cleaned up (`cleanUpFailedUpload`), or this process
    /// remembers writing it from this very source. Verify this candidate
    /// on the open handle before changing any data or metadata.
    private static func uploadResumeOffset(
        partial: SFTPAttributes?, path: String, source: LocalSourceIdentity, recordKey: String
    ) throws(SFTPError) -> UInt64 {
        guard let partial else { return 0 }
        guard let partialSize = partial.size, partial.modificationTime != nil, !isSymbolicLink(partial) else {
            throw .destinationConflict(path: path)
        }
        guard source.size >= partialSize else { return 0 }
        let recorded = uploadResumeRecords.withLock { $0[recordKey] }
        if let recorded, recorded.source == source { return min(partialSize, recorded.confirmedOffset) }
        return partial.modificationTime == source.sftpModificationTime ? partialSize : 0
    }

    /// The mode an upload to a destination with `destination`'s attributes
    /// leaves. A regular file keeps its own, as does one whose server sends
    /// no type bits; a symbolic link's 0777 is not a file's mode, so a link
    /// to a regular file passes on its target's; anything else, or nothing
    /// there, is a new name with the source's bits.
    static func uploadMode(
        destination: SFTPAttributes?, linkTarget: SFTPAttributes?, stamp: LocalSourceStamp
    ) -> UploadMode {
        func regularBits(_ attributes: SFTPAttributes?) -> UInt32? {
            guard let mode = attributes?.permissions else { return nil }
            let type = mode & UInt32(S_IFMT)
            return type == 0 || type == UInt32(S_IFREG) ? mode & 0o7777 : nil
        }
        if let destination, isSymbolicLink(destination) {
            return regularBits(linkTarget).map(UploadMode.keep) ?? .create(stamp.permissions)
        }
        return regularBits(destination).map(UploadMode.keep) ?? .create(stamp.permissions)
    }

    static func isSymbolicLink(_ attributes: SFTPAttributes) -> Bool {
        (attributes.permissions ?? 0) & UInt32(S_IFMT) == UInt32(S_IFLNK)
    }

    /// Opens the remote partial for writing. From zero, the partial is this
    /// transfer's own file: the old name goes, and the new one is created
    /// exclusively. A handle another process still holds then writes into a
    /// file nobody commits — never into this one after it is renamed into place.
    private func openUploadPartial(
        _ destination: UploadDestination, offset: UInt64, descriptor: Int32,
        permissions: UInt32, session: SFTPSession
    ) async throws(SFTPError) -> SFTPHandle {
        let partialPath = destination.partialPath
        if offset > 0 {
            let handle = try await session.open(path: partialPath, flags: [.read, .write])
            do throws(SFTPError) {
                try await verifyResumePrefix(
                    offset, partialPath: partialPath, descriptor: descriptor, handle: handle, session: session)
                return handle
            } catch {
                await cleanUpRemote { try? await session.close(handle) }
                throw error
            }
        }
        if destination.partial != nil { try await session.remove(path: partialPath) }
        do throws(SFTPError) {
            return try await session.open(
                path: partialPath, flags: [.write, .create, .exclude],
                attributes: SFTPAttributes(permissions: permissions))
        } catch {
            // OpenSSH answers an exclusive create of an existing name with
            // a plain FAILURE: someone else made the partial since the check.
            if error.isPlainServerFailure { throw .destinationConflict(path: partialPath) }
            throw error
        }
    }

    /// What a failed upload left: the remote handle if still open, the
    /// partial, whether to keep it, and what a resume would be checked against.
    struct FailedUpload {
        var handle: SFTPHandle?
        var partialPath: String
        var keep: Bool
        var source: LocalSourceIdentity
        var accessTime: UInt32
        var recordKey: String
    }

    /// A fully written partial: its final mode, CLOSE, the rename over the
    /// destination, and its resume record forgotten.
    private func finishUpload(
        _ target: UploadTarget, transfer: FileTransfer, session: SFTPSession
    ) async throws(SFTPError) {
        // By handle, after the last acknowledged write (which clears a
        // set-id bit) and before CLOSE: a path could be swapped for a
        // link meanwhile. Failing leaves the filling mode, which grants
        // group and others no more than this one.
        if let final = target.finalPermissions {
            try? await session.fsetStat(handle: target.handle, attributes: SFTPAttributes(permissions: final))
        }
        try await session.close(target.handle)
        if let condition = transfer.editCondition {
            try await commitEdit(transfer, partial: target.partialPath, condition: condition, session: session)
        } else {
            try await commitUpload(
                session: session, partialPath: target.partialPath, destinationPath: transfer.remotePath,
                mayReplace: target.resolution != .fail)
        }
        Self.uploadResumeRecords.withLock { $0[target.recordKey] = nil }
    }

    /// After a failed upload: close `handle` if still open, then either keep
    /// the partial at a safe resume point or remove it.
    private func cleanUpFailedUpload(
        _ failed: FailedUpload, confirmedOffset: () -> UInt64, session: SFTPSession
    ) async {
        let (handle, partialPath, recordKey) = (failed.handle, failed.partialPath, failed.recordKey)
        let (source, accessTime) = (failed.source, failed.accessTime)
        let handleClosed = Mutex(handle == nil)
        if let handle {
            await cleanUpRemote {
                do {
                    try await session.close(handle)
                    handleClosed.withLock { $0 = true }
                } catch {}
            }
        }
        guard failed.keep else {
            Self.uploadResumeRecords.withLock { $0[recordKey] = nil }
            await cleanUpRemote { try? await session.remove(path: partialPath) }
            return
        }
        // Concurrent WRITE tasks can reach the server out of offset order.
        // File size may include holes beyond the acknowledged contiguous
        // prefix. CLOSE is a barrier against late writes; only then truncate
        // and stamp a safe resume point.
        guard handleClosed.withLock({ $0 }) else { return }
        let prefix = confirmedOffset()
        let modificationTime = source.sftpModificationTime
        await cleanUpRemote {
            do {
                try await session.setStat(
                    path: partialPath,
                    attributes: SFTPAttributes(
                        size: prefix, accessTime: accessTime, modificationTime: modificationTime))
                Self.uploadResumeRecords.withLock {
                    $0[recordKey] = UploadResumeRecord(source: source, confirmedOffset: prefix)
                }
            } catch {}
        }
    }

    /// A source is uploaded as it was when it was opened, or not at all:
    /// the same file at the same name, the same size, the same mtime. A
    /// file that was truncated, grew, was rewritten or was replaced while
    /// it was read produced an upload that is none of its versions.
    static func verifySourceUnchanged(
        descriptor: Int32, path: String, opened: LocalSourceIdentity
    ) throws(SFTPError) {
        var now = Darwin.stat()
        guard Darwin.fstat(descriptor, &now) == 0 else {
            throw .localIOFailed(operation: "fstat", code: errno)
        }
        var named = Darwin.stat()
        guard LocalSourceIdentity(now) == opened, fstatat(AT_FDCWD, path, &named, 0) == 0,
            named.st_dev == opened.device, named.st_ino == opened.inode
        else { throw .sourceChanged(path: path) }
    }

    /// The write side of the window: `pread` a block locally, send WRITE,
    /// keep up to `pipelineDepth` unanswered.
    /// An opened upload: both ends, and the range still to move.
    struct UploadPipe {
        var handle: SFTPHandle
        var descriptor: Int32
        var sourcePath: String
        var offset: UInt64
        var total: UInt64
    }

    private func pipeUpload(
        _ pipe: UploadPipe, session: SFTPSession, progress: ProgressHandler?, abort: AbortFlag
    ) async throws(SFTPError) -> UInt64 {
        let (handle, descriptor, sourcePath) = (pipe.handle, pipe.descriptor, pipe.sourcePath)
        let (offset, total) = (pipe.offset, pipe.total)
        var nextOffset = offset
        var moved: UInt64 = 0
        var sourceDrained = offset >= total
        var pending: [PendingBlock<Void>] = []
        pending.reserveCapacity(configuration.pipelineDepth)
        defer { for item in pending { item.task.cancel() } }

        while !sourceDrained || !pending.isEmpty {
            if abort.isSet || Task.isCancelled {
                for item in pending { item.task.cancel() }
                throw SFTPError.cancelled
            }
            while pending.count < configuration.pipelineDepth, !sourceDrained {
                let length = min(UInt64(configuration.blockSize), total - nextOffset)
                let requestOffset = nextOffset
                let block = try readAll(descriptor: descriptor, count: Int(length), at: requestOffset)
                // A short or empty local read before the size the source
                // had at open means it shrank mid-transfer. Uploading what
                // was read would replace the destination with a truncated
                // copy and report it complete.
                guard block.count == Int(length) else {
                    throw SFTPError.sourceChanged(path: sourcePath)
                }
                let task = Task<Void, any Error> {
                    try await session.write(handle: handle, offset: requestOffset, data: block)
                }
                pending.append(PendingBlock(offset: requestOffset, length: block.count, task: task))
                nextOffset += UInt64(block.count)
                if nextOffset >= total { sourceDrained = true }
            }
            guard !pending.isEmpty else { break }
            let first = pending.removeFirst()
            _ = try await taskValue(first.task)
            moved += UInt64(first.length)
            progress?(SFTPTransferProgress(
                completedBytes: first.offset + UInt64(first.length), totalBytes: total))
        }
        return moved
    }

    /// RENAME the partial over the destination. When the policy allows
    /// replacing it, `posix-rename` is used if the server advertises it.
    /// Otherwise version 3's RENAME fails against an existing destination,
    /// and the replacement is done in steps that never leave the old
    /// content without a name: the destination is renamed aside, the
    /// partial renamed into place, and only then is the old copy removed.
    /// A failure in between renames the old copy back. Only when that,
    /// too, fails does the commit end with the two copies apart, and then
    /// `.replaceIncomplete` says where each of them is.
    ///
    /// When the policy does not allow replacing (`.fail`), version 3's
    /// RENAME is the point: it refuses a destination that appeared after
    /// the check, where `posix-rename` replaced it.
    private func commitUpload(
        session: SFTPSession,
        partialPath: String,
        destinationPath: String,
        mayReplace: Bool
    ) async throws(SFTPError) {
        if mayReplace, try await session.posixRename(from: partialPath, to: destinationPath) {
            return
        }
        let refusal: SFTPError
        do throws(SFTPError) {
            try await session.rename(from: partialPath, to: destinationPath)
            return
        } catch {
            refusal = error
        }
        // OpenSSH's server answers SSH_FX_FAILURE for an existing
        // destination; the code is not checked because draft-02 assigns no
        // specific one. Anything else, or a policy that keeps the
        // destination, is the answer.
        guard mayReplace, case .server = refusal else { throw refusal }

        try await replaceByRenaming(
            session: session, partialPath: partialPath, destinationPath: destinationPath, refusal: refusal)
    }

    func replaceByRenaming(
        session: SFTPSession, partialPath: String, destinationPath: String, refusal: SFTPError? = nil
    ) async throws(SFTPError) {
        let aside = destinationPath + ".corta-old-" + String(UInt32.random(in: .min ... .max), radix: 16)
        do throws(SFTPError) {
            // Version 3 RENAME refuses an existing name, so this never
            // displaces anything; a destination that is not there fails
            // here, and the first refusal was about something else.
            try await session.rename(from: destinationPath, to: aside)
        } catch {
            throw refusal ?? error
        }
        do throws(SFTPError) {
            try await session.rename(from: partialPath, to: destinationPath)
        } catch {
            // Once the old name has moved, cancellation must not abandon
            // the rollback or its reply. Apply the same deadline as CLOSE.
            let restored = Mutex(false)
            await cleanUpRemote {
                do {
                    try await session.rename(from: aside, to: destinationPath)
                    restored.withLock { $0 = true }
                } catch {}
            }
            guard restored.withLock({ $0 }) else {
                throw .replaceIncomplete(
                    destination: destinationPath, previousCopy: aside, newCopy: partialPath)
            }
            if Task.isCancelled { throw .cancelled }
            throw error
        }
        // The new content is in place; the old copy is only clutter now,
        // and a failed REMOVE leaves it under a name that says what it is.
        try? await session.remove(path: aside)
    }
}
