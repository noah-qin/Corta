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

extension SFTPTransferEngine {
    /// The target shown to the user. The predicate reads a private probe
    /// beside the approved snapshot, on the transfer executor.
    public enum EditCondition: Sendable {
        case missing
        case existing(SFTPAttributes, matches: @Sendable (URL) -> Bool)

        func check(_ path: String, session: SFTPSession) async throws(SFTPError) -> SFTPAttributes? {
            let current: SFTPAttributes
            do {
                current = try await session.lstat(path: path)
            } catch SFTPError.server(let status) where status.code == .noSuchFile {
                if case .missing = self { return nil }
                throw .destinationConflict(path: path)
            }
            // Reading the probe can itself advance atime.
            guard case .existing(let expected, _) = self,
                current.size == expected.size, current.modificationTime == expected.modificationTime,
                current.permissions == expected.permissions, current.userID == expected.userID,
                current.groupID == expected.groupID else { throw .destinationConflict(path: path) }
            return current
        }
    }

    @discardableResult
    public func uploadEdit(
        from snapshot: URL, to remotePath: String, expecting condition: EditCondition,
        progress: ProgressHandler? = nil
    ) async throws(SFTPError) -> SFTPTransferReceipt {
        try await upload(FileTransfer(
            localPath: snapshot.path, remotePath: remotePath, policy: .overwrite,
            partialDisposition: .remove, progress: progress, editCondition: condition))
    }

    struct UploadDestination {
        let partialPath: String
        let attributes: SFTPAttributes?
        let partial: SFTPAttributes?
    }

    func uploadDestination(
        _ transfer: FileTransfer, session: SFTPSession
    ) async throws(SFTPError) -> UploadDestination {
        let path = transfer.remotePath
        let partial = Self.partialPath(for: path)
        if let condition = transfer.editCondition {
            // A failed rollback leaves the new bytes under this name.
            // A retry must never remove or reuse that recovery copy.
            let current = try await condition.check(path, session: session)
            return UploadDestination(partialPath: partial + "-" + UUID().uuidString, attributes: current, partial: nil)
        }
        let current = try? await session.lstat(path: path)
        let previous = try? await session.lstat(path: partial)
        // A directory decision never grants permission to discard a
        // separate remote partial. Check under the file claim on each
        // attempt, before either opening or removing the staging file.
        if transfer.isDirectoryEntry, previous != nil {
            throw .destinationConflict(path: partial)
        }
        return UploadDestination(partialPath: partial, attributes: current, partial: previous)
    }

    /// Called after the last WRITE and CLOSE, still holding this attempt's
    /// destination lock. SFTP has no conditional replacement: another
    /// writer can still race the last LSTAT and the replacing rename.
    func commitEdit(
        _ transfer: FileTransfer, partial: String, condition: EditCondition, session: SFTPSession
    ) async throws(SFTPError) {
        let path = transfer.remotePath
        switch condition {
        case .missing:
            _ = try await condition.check(path, session: session)
            guard !Task.isCancelled else { throw .cancelled }
            // Plain v3 RENAME also refuses a name created after the check.
            do throws(SFTPError) {
                try await session.rename(from: partial, to: path)
            } catch {
                // v3 can report an existing target as a generic failure.
                if case .server = error { _ = try await condition.check(path, session: session) }
                throw error
            }
        case .existing:
            try await verifyExistingEdit(transfer, condition: condition, session: session)
            if session.capabilities?.supportsPosixRename == true {
                if try await session.posixRename(from: partial, to: path) { return }
                // An advertised extension answered unsupported. That round
                // trip could itself have raced a writer.
                try await verifyExistingEdit(transfer, condition: condition, session: session)
            }
            // Go straight to moving the existing target aside. Trying a
            // plain rename first would silently recreate a deleted target.
            try await replaceByRenaming(session: session, partialPath: partial, destinationPath: path)
        }
    }

    private func verifyExistingEdit(
        _ transfer: FileTransfer, condition: EditCondition, session: SFTPSession
    ) async throws(SFTPError) {
        let path = transfer.remotePath
        guard case .existing(_, let matches) = condition else { throw .destinationConflict(path: path) }
        _ = try await condition.check(path, session: session)
        let probe = URL(fileURLWithPath: transfer.localPath).deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString)
        let download = FileTransfer(
            localPath: probe.path, remotePath: path, policy: .fail,
            partialDisposition: .remove, progress: transfer.progress)
        // Use the same session, size limit and transfer slot. Acquiring a
        // second slot for the probe could deadlock a full queue.
        let owned = Mutex<LocalPartialIdentity?>(nil)
        do {
            _ = try await downloadOnce(download, session: session, ownedPartial: owned)
        } catch SFTPError.server(let status) where status.code == .noSuchFile {
            throw .destinationConflict(path: path)
        } catch SFTPError.sourceChanged {
            throw .destinationConflict(path: path)
        }
        let unchanged = matches(probe)
        try? FileManager.default.removeItem(at: probe)
        guard !Task.isCancelled else { throw .cancelled }
        guard unchanged else { throw .destinationConflict(path: path) }
        _ = try await condition.check(path, session: session)
        guard !Task.isCancelled else { throw .cancelled }
    }
}
