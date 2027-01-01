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
import CortaSFTP
import Foundation

extension RemoteEditCoordinator {
    // MARK: - Upload

    /// The prompt's Upload: check the remote before anything is sent.
    func upload(_ pending: PendingUpload) {
        guard pendingUploads.contains(pending), !pendingConflicts.contains(where: { $0.id == pending.id }),
            uploadsInFlight.insert(pending.id).inserted else { return }
        Task { await prepareUpload(pending) }
    }

    private func prepareUpload(_ pending: PendingUpload) async {
        let copy = pending.copy
        let snapshot = store.approvalsURL.appendingPathComponent(UUID().uuidString)
        var retained = false
        defer { if !retained { try? FileManager.default.removeItem(at: snapshot) } }
        do {
            try await Self.makeSnapshot(
                from: store.localURL(for: copy), at: snapshot, rootURL: store.rootURL)
            guard let digest = await readDigest(at: snapshot),
                digest == pending.contentDigest else {
                try? FileManager.default.removeItem(at: snapshot)
                pendingUploads.removeAll { $0.id == copy.id }
                setDigest(nil, for: copy.id)
                uploadsInFlight.remove(copy.id)
                await noteLocalWrite(copyID: copy.id)
                return
            }
            removeSnapshot(copy.id)
            approvedSnapshots[copy.id] = snapshot
            retained = true
            await checkRemoteAndUpload(copy)
        } catch {
            uploadsInFlight.remove(copy.id)
            presenter.showError(SFTPBrowserModel.errorMessage(
                .localIOFailed(operation: "snapshot approved content", code: EIO), host: copy.host))
            askAgain(copy)
        }
    }

    @concurrent nonisolated static func makeSnapshot(
        from source: URL, at snapshot: URL, rootURL: URL
    ) async throws {
        try RemoteEditStore.secureCopy(at: snapshot, rootURL: rootURL)
        try await coordinatedRead(at: source) { url in
            guard RemoteEditStore.contains(url, in: rootURL) else { throw POSIXError(.EACCES) }
            try FileManager.default.copyItem(at: url, to: snapshot)
        }
        try RemoteEditStore.secureCopy(at: snapshot, rootURL: rootURL)
    }

    private nonisolated static let coordination = DispatchQueue(label: "Corta.RemoteEdit.Read", qos: .utility)

    nonisolated static func coordinatedRead<T: Sendable>(
        at source: URL, _ read: @escaping @Sendable (URL) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            coordination.async {
                let timeout = DispatchWorkItem { NSLog("Corta remote edit is still waiting for file coordination") }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: timeout)
                defer { timeout.cancel() }
                var failure: NSError?
                var result: Result<T, Error>?
                NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &failure) { url in
                    result = Result {
                        guard url.standardizedFileURL == source.standardizedFileURL,
                              DigestStamp(url) != nil else { throw POSIXError(.EACCES) }
                        return try read(url)
                    }
                }
                if let failure {
                    continuation.resume(throwing: failure)
                } else {
                    continuation.resume(with: result ?? .failure(POSIXError(.EIO)))
                }
            }
        }
    }

    /// The prompt's Dismiss: not this edit. The copy stays watched, and the
    /// next save prompts again.
    func dismissUpload(_ pending: PendingUpload) {
        guard !uploadsInFlight.contains(pending.id), !pendingConflicts.contains(where: { $0.id == pending.id }),
            pendingUploads.contains(pending) else { return }
        removeSnapshot(pending.id)
        pendingUploads.removeAll { $0.id == pending.id }
        store.recordApproved(pending.copy, digest: pending.contentDigest)

        // The watcher coalesces saves while a question is open. Dismiss
        // only the displayed version and offer the later save separately.
        guard let latest = digests[pending.id], latest != pending.contentDigest else { return }
        pendingUploads.append(PendingUpload(copy: pending.copy, contentDigest: latest))
        askAgain(pending.copy)
    }

    /// Even a metadata conflict needs a content version. Upload Anyway
    /// may replace only the version behind that decision.
    private func remoteVersion(_ copy: RemoteEditStore.RemoteCopy) async throws -> RemoteVersion {
        let current = try await withClient(for: copy.host) { client in
            try await client.lstat(path: copy.remotePath)
        }
        let probe = store.approvalsURL.appendingPathComponent(UUID().uuidString)
        try store.secureCopy(at: probe)
        defer { try? FileManager.default.removeItem(at: probe) }
        _ = try await withTransferClient(for: copy.host) { client, progress in
            try await client.download(remotePath: copy.remotePath, to: probe,
                policy: .fail, partialDisposition: .remove, progress: progress)
        }
        guard let digest = await readDigest(at: probe) else {
            throw SFTPError.localIOFailed(operation: "read remote version", code: EIO)
        }
        return RemoteVersion(attributes: current, digest: digest)
    }

    private func checkRemoteAndUpload(
        _ copy: RemoteEditStore.RemoteCopy, requireDecision: Bool = false
    ) async {
        do {
            let version = try await remoteVersion(copy)
            // Legacy copies without a digest always need a decision.
            if !requireDecision, version.attributes.size == copy.remoteSize,
                version.attributes.modificationTime == copy.remoteMTime, version.digest == copy.remoteDigest
            {
                await performUpload(copy, expecting: version.condition)
            } else {
                uploadsInFlight.remove(copy.id)
                presentConflict(copy, remote: version)
            }
        } catch {
            uploadsInFlight.remove(copy.id)
            let error = Self.sftpError(error)
            if case .server(let status) = error, status.code == .noSuchFile {
                presentConflict(copy, remote: nil)
            } else {
                presenter.showError(
                    SFTPBrowserModel.errorMessage(error, host: copy.host))
                askAgain(copy)
            }
        }
    }

    /// After a failed check or upload the decision is still owed: ask it
    /// again. Left pending without a prompt, the edit was stuck — no later
    /// save prompted while it stayed pending, and nothing offered a retry.
    private func askAgain(_ copy: RemoteEditStore.RemoteCopy) {
        removeSnapshot(copy.id)
        // After the failing call has unwound and released its in-flight
        // mark. The production prompt is modal, and an Upload answered inside
        // it would start before that mark was cleared.
        Task { @MainActor [weak self] in
            guard let self,
                let pending = self.pendingUploads.first(where: { $0.id == copy.id }),
                !self.uploadsInFlight.contains(copy.id)
            else { return }
            self.presenter.promptUpload(pending)
        }
    }

    private func presentConflict(
        _ copy: RemoteEditStore.RemoteCopy, remote: RemoteVersion?
    ) {
        let conflict = UploadConflict(
            copy: copy,
            remoteDescription: remote.map {
                SFTPBrowserModel.describe(
                    size: $0.attributes.size,
                    modified: $0.attributes.modificationTime.map {
                        Date(timeIntervalSince1970: TimeInterval($0))
                    })
            } ?? L10n.text("remoteEdit.conflict.deleted"),
            atDownloadDescription: SFTPBrowserModel.describe(
                size: copy.remoteSize,
                modified: copy.remoteMTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }),
            remoteDeleted: remote == nil, version: remote)
        pendingConflicts.removeAll { $0.id == conflict.id }
        pendingConflicts.append(conflict)
        presenter.promptConflict(conflict)
    }

    /// The conflict sheet's answer. Upload Anyway overwrites the changed
    /// remote if it still matches the conflict. Re-download
    /// discards the local edits by overwriting the local copy — the choice
    /// says so, and the copy's editor window still holding the old content
    /// is the editor's own reload question, not Corta's; Save Local Copy
    /// Elsewhere leaves both sides exactly as they are.
    func resolveConflict(_ conflictID: String, choice: ConflictChoice) {
        guard let conflict = pendingConflicts.first(where: { $0.id == conflictID }) else { return }
        let copy = conflict.copy
        guard !uploadsInFlight.contains(copy.id) else { return }
        switch choice {
        case .uploadAnyway:
            uploadsInFlight.insert(copy.id)
            pendingConflicts.removeAll { $0.id == conflictID }
            Task { [weak self] in
                guard let self else { return }
                await self.performUpload(copy, expecting: conflict.version?.condition ?? .missing)
            }
        case .redownload:
            // In flight, and the decision still open, until it is known how
            // this went: nothing else starts on the copy meanwhile, and a
            // failure has the conflict and its approved snapshot to go back to.
            uploadsInFlight.insert(copy.id)
            Task { [weak self] in await self?.redownload(conflict) }
        case .saveCopyElsewhere(let destination):
            uploadsInFlight.insert(copy.id)
            Task { await saveCopyElsewhere(copy, at: destination, conflict: conflict) }
        case .dismiss:
            removeSnapshot(copy.id)
            pendingConflicts.removeAll { $0.id == conflictID }
            if let pending = pendingUploads.first(where: { $0.id == conflictID }) {
                dismissUpload(pending)
            }
        }
    }

    private func saveCopyElsewhere(
        _ copy: RemoteEditStore.RemoteCopy, at destination: URL, conflict: UploadConflict
    ) async {
        let digest: String?
        do {
            // The save panel already asked about replacing an existing
            // file — consent to replace it with the copy, not to lose it
            // when the copy fails.
            digest = try await Self.copyReplacingInBackground(store.localURL(for: copy), at: destination)
        } catch {
            uploadsInFlight.remove(copy.id)
            // Said, and the decision asked again: dropped, it told the user
            // nothing; kept silently, it blocked every later upload prompt.
            let nsError = error as NSError
            let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            let code =
                underlying?.code
                ?? (nsError.domain == NSPOSIXErrorDomain ? nsError.code : Int(EIO))
            presenter.showError(SFTPBrowserModel.errorMessage(
                .localIOFailed(operation: "save copy", code: Int32(clamping: code)),
                host: copy.host))
            presenter.promptConflict(conflict)
            return
        }
        uploadsInFlight.remove(copy.id)
        removeSnapshot(copy.id)
        pendingConflicts.removeAll { $0.id == copy.id }
        pendingUploads.removeAll { $0.id == copy.id }
        setDigest(digest, for: copy.id)
        store.recordApproved(copy, digest: digest)
        // A save in the editor while the copy ran is still a new decision.
        await noteLocalWrite(copyID: copy.id)
    }

    @concurrent nonisolated private static func copyReplacingInBackground(
        _ source: URL, at destination: URL
    ) async throws -> String? {
        try copyReplacing(source, at: destination)
        return RemoteEditStore.sha256Hex(ofFile: destination)
    }

    /// Copies `source` to `destination`, replacing a file already there
    /// only once the copy is complete: the copy is made beside the
    /// destination under a name of its own and `rename(2)`d over it, so a
    /// failure — a missing source, a full disk, no permission — leaves the
    /// existing file exactly as it was. The destination being the source
    /// itself is already the requested state.
    nonisolated static func copyReplacing(
        _ source: URL, at destination: URL, journal: URL = ExportStaging.journalDirectory
    ) throws {
        let input = Darwin.open(source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(input) }
        var sourceInfo = Darwin.stat()
        guard fstat(input, &sourceInfo) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard sourceInfo.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }

        var destinationInfo = Darwin.stat()
        if fstatat(AT_FDCWD, destination.path, &destinationInfo, 0) == 0,
            sourceInfo.st_dev == destinationInfo.st_dev,
            sourceInfo.st_ino == destinationInfo.st_ino
        {
            return
        }
        try ExportStaging.replace(destination, journal: journal) { temporary in
            let output = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(output) }
            guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0, fsync(output) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private func removeSnapshot(_ id: String) {
        if let url = approvedSnapshots.removeValue(forKey: id) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func performUpload(
        _ copy: RemoteEditStore.RemoteCopy, expecting condition: SFTPTransferEngine.EditCondition
    ) async {
        guard let url = approvedSnapshots[copy.id] else {
            uploadsInFlight.remove(copy.id)
            askAgain(copy)
            return
        }
        do {
            _ = try await withTransferClient(for: copy.host) { client, progress in
                try await client.uploadEdit(from: url, to: copy.remotePath, expecting: condition, progress: progress)
            }
            let stamp = try? await withClient(for: copy.host) { client in
                try await client.lstat(path: copy.remotePath)
            }
            let digest = await readDigest(at: url)
            store.updateRemoteStamp(
                copy, size: stamp?.size, mtime: stamp?.modificationTime,
                digest: digest)
            setDigest(digest, for: copy.id)
            pendingUploads.removeAll { $0.id == copy.id }
            pendingConflicts.removeAll { $0.id == copy.id }
            removeSnapshot(copy.id)
            uploadsInFlight.remove(copy.id)
            await noteLocalWrite(copyID: copy.id)
        } catch {
            if case .destinationConflict(let path) = Self.sftpError(error), path == copy.remotePath {
                // Preserve the approved snapshot. Even if the file changes
                // back during this refresh, no automatic retry is allowed.
                await checkRemoteAndUpload(copy, requireDecision: true)
                return
            }
            uploadsInFlight.remove(copy.id)
            // The pending entry stays: the decision is still owed. The
            // wording says what is known about the remote: untouched after
            // a refusal, unknown after a lost connection, and split in two
            // when a replacement could not be finished or undone.
            let error = Self.sftpError(error)
            let key: String
            switch error {
            case .replaceIncomplete: key = "remoteEdit.uploadIncomplete"
            case .transport: key = "remoteEdit.uploadUncertain"
            default: key = "remoteEdit.uploadFailed"
            }
            presenter.showError(
                L10n.format(
                    key, SFTPBrowserModel.peerText(copy.remotePath), copy.host,
                    SFTPBrowserModel.errorMessage(error, host: copy.host)))
            askAgain(copy)
        }
    }

    /// Fetches the remote file beside the copy and swaps it in once it is
    /// whole. Three endings, and what each means for the decision:
    ///
    /// - It did not arrive: the copy is untouched, the error is said and the
    ///   conflict is asked again. Left pending without a prompt, no later save
    ///   would ever have prompted.
    /// - The copy was saved while it came: that save is newer than the choice
    ///   to discard the edits, so it stands, and is a new edit to decide on.
    /// - It is in place, whatever follows: the copy *is* the remote version
    ///   from then on, and a failure to re-tighten its mode is said as that,
    ///   not as a re-download that did not happen.
    private func redownload(_ conflict: UploadConflict) async {
        let copy = conflict.copy
        let url = store.localURL(for: copy)
        guard let discarded = pendingUploads.first(where: { $0.id == copy.id })?.contentDigest else {
            redownloadFailed(conflict, error: .localIOFailed(operation: "read local copy", code: EIO))
            return
        }
        let incoming = store.approvalsURL.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: incoming) }
        let attributes: SFTPAttributes
        let digest: String
        do {
            let original = try await Self.redownloadVersion(at: url)
            guard original.digest == discarded else {
                await redownloadSuperseded(copy, discarded: discarded)
                return
            }
            try store.secureCopy(at: incoming)
            attributes = try await withTransferClient(for: copy.host) { client, progress in
                let attributes = try await client.lstat(path: copy.remotePath)
                try await client.download(
                    remotePath: copy.remotePath, to: incoming,
                    policy: .fail, partialDisposition: .remove, progress: progress)
                return attributes
            }
            try store.secureCopy(at: incoming)
            digest = try await Self.redownloadVersion(at: incoming).digest
            let current = try await Self.redownloadVersion(at: url)
            guard current.digest == discarded, current.stamp == original.stamp,
                try await Self.replaceRedownload(incoming, at: url, root: store.rootURL, expected: current.stamp)
            else {
                await redownloadSuperseded(copy, discarded: discarded)
                return
            }
        } catch {
            let failure = error as? SFTPError ?? .localIOFailed(operation: "replace local copy", code: EIO)
            redownloadFailed(conflict, error: Task.isCancelled ? .cancelled : failure)
            return
        }
        finishRedownload(copy, at: url, attributes: attributes, digest: digest)
    }

    private func finishRedownload(
        _ copy: RemoteEditStore.RemoteCopy, at url: URL, attributes: SFTPAttributes, digest: String
    ) {
        store.updateRemoteStamp(
            copy, size: attributes.size, mtime: attributes.modificationTime, digest: digest)
        setDigest(digest, for: copy.id)
        pendingConflicts.removeAll { $0.id == copy.id }
        pendingUploads.removeAll { $0.id == copy.id }
        removeSnapshot(copy.id)
        uploadsInFlight.remove(copy.id)
        // The rename replaced the copy's inode; the watch's descriptor points
        // at the old one.
        watch(copy)
        do {
            try secureFile(url)
        } catch {
            presenter.showError(L10n.format(
                "remoteEdit.redownloadUnsecured", SFTPBrowserModel.peerText(copy.remotePath), copy.host))
        }
    }

    private func redownloadFailed(_ conflict: UploadConflict, error: SFTPError) {
        uploadsInFlight.remove(conflict.id)
        presenter.showError(SFTPBrowserModel.errorMessage(error, host: conflict.copy.host))
        // A prompt answered during that error's alert may have settled it.
        guard pendingConflicts.contains(where: { $0.id == conflict.id }) else { return }
        presenter.promptConflict(conflict)
    }

    /// Back to where a fresh edit starts: the decision that was open was about
    /// content the save replaced.
    private func redownloadSuperseded(_ copy: RemoteEditStore.RemoteCopy, discarded: String) async {
        pendingConflicts.removeAll { $0.id == copy.id }
        pendingUploads.removeAll { $0.id == copy.id }
        removeSnapshot(copy.id)
        uploadsInFlight.remove(copy.id)
        setDigest(discarded, for: copy.id)
        presenter.showError(L10n.format(
            "remoteEdit.redownloadSuperseded", SFTPBrowserModel.peerText(copy.remotePath)))
        await noteLocalWrite(copyID: copy.id)
    }

    /// The `catch` narrowing helper, shared with the browser model.
    static func sftpError(_ error: any Error) -> SFTPError {
        SFTPBrowserModel.sftpError(error)
    }
}
