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
import CortaTerminal
import Foundation
import Testing
@testable import Corta

extension RemoteEditCoordinatorTests {
    @Test("project review leaves a conflict and a cancelled upload unresolved")
    func projectReviewDoesNotResolveConflictsOrUploads() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let copy = try await fixture.coordinator.materialize(
            host: "build-box", remotePath: "/srv/app/main.rs")
        try "local v2".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        fixture.coordinator.pendingConflicts = [.init(
            copy: copy, remoteDescription: "remote v2", atDownloadDescription: "remote v1",
            remoteDeleted: false)]
        fixture.coordinator.pendingUploads = [.init(
            copy: copy, contentDigest: RemoteEditStore.sha256Hex(Data("local v2".utf8)))]
        let transfers = fixture.fake.transferCalls.count
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "build-box"),
            directory: "/srv/app", usesAlias: true)
        let reviewed = try #require(await fixture.store.reviewProject(project)?.first)
        #expect(reviewed.conflict && reviewed.needsReview)
        #expect(fixture.coordinator.pendingConflicts.count == 1)
        #expect(fixture.coordinator.pendingUploads.count == 1)
        #expect(fixture.fake.transferCalls.count == transfers)
        #expect(try String(contentsOf: fixture.localCopyURL, encoding: .utf8) == "local v2")
    }

    private func stageConflict(
        _ fixture: Fixture, _ content: String
    ) async throws -> RemoteEditCoordinator.UploadConflict {
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        // Fresh content each stage: the digest baseline moves with
        // every resolution, and an unchanged write prompts nothing.
        try content.write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        fixture.fake.lstatResults["/srv/app/main.rs"] =
            SFTPAttributes(size: 999, modificationTime: 5000)
        fixture.coordinator.upload(pending)
        await waitUntil("conflict presented") {
            !fixture.coordinator.pendingConflicts.isEmpty
        }
        return try #require(fixture.coordinator.pendingConflicts.first)
    }

    @Test("upload anyway overwrites; save-elsewhere and dismiss send nothing")
    func conflictResolutions() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        // Upload anyway: the upload is sent despite the drift.
        var conflict = try await stageConflict(fixture, "edit one")
        fixture.coordinator.resolveConflict(conflict.id, choice: .uploadAnyway)
        // The transfer call is recorded at the start of the fake's upload;
        // the manifest re-stamp is the flow's last step. Waiting for the
        // call alone lets the next stage's stamp reset lose the race
        // against the trailing re-stamp (full-suite load), silently
        // erasing the drift stage two needs to see.
        await waitUntil("uploaded anyway and re-stamped") {
            fixture.fake.transferCalls.contains { $0.isUpload }
                && fixture.store.copies[fixture.copyID]?.remoteMTime == 5000
        }
        #expect(fixture.fake.transferCalls.last?.policy == "overwrite")

        // Save elsewhere: both sides left alone, the copy written out.
        fixture.store.updateRemoteStamp(
            fixture.store.copies[fixture.copyID]!, size: 100, mtime: 1000)
        conflict = try await stageConflict(fixture, "edit two")
        // A copy that cannot be written is said, and the decision asked again.
        let prompted = fixture.recorder.conflicts.count
        let errorsBefore = fixture.recorder.errors.count
        let unwritable = fixture.root.appendingPathComponent("missing/dir/saved.rs")
        fixture.coordinator.resolveConflict(conflict.id, choice: .saveCopyElsewhere(unwritable))
        await waitUntil("save failure reported") { fixture.recorder.errors.count == errorsBefore + 1 }
        #expect(fixture.recorder.errors.count == errorsBefore + 1)
        #expect(fixture.recorder.conflicts.count == prompted + 1)
        #expect(fixture.coordinator.pendingConflicts.count == 1)
        // A file the save panel agreed to replace is replaced.
        let elsewhere = fixture.root.appendingPathComponent("saved.rs")
        try "old".write(to: elsewhere, atomically: true, encoding: .utf8)
        fixture.coordinator.resolveConflict(conflict.id, choice: .saveCopyElsewhere(elsewhere))
        await waitUntil("saved elsewhere") { fixture.coordinator.pendingConflicts.isEmpty }
        #expect((try? String(contentsOf: elsewhere, encoding: .utf8)) == "edit two")
        #expect(fixture.coordinator.pendingConflicts.isEmpty)
        #expect(try String(contentsOf: fixture.localCopyURL, encoding: .utf8) == "edit two")
        let uploadsBefore = fixture.fake.transferCalls.filter { $0.isUpload }.count
        #expect(uploadsBefore == 1)

        // Dismiss: nothing happens, and nothing is sent.
        fixture.store.updateRemoteStamp(
            fixture.store.copies[fixture.copyID]!, size: 100, mtime: 1000)
        conflict = try await stageConflict(fixture, "edit three")
        fixture.coordinator.resolveConflict(conflict.id, choice: .dismiss)
        fixture.coordinator.resolveConflict(conflict.id, choice: .uploadAnyway)
        #expect(fixture.coordinator.pendingConflicts.isEmpty)
        #expect(fixture.coordinator.pendingUploads.isEmpty)
        #expect(try String(contentsOf: fixture.localCopyURL, encoding: .utf8) == "edit three")
        #expect(try String(contentsOf: elsewhere, encoding: .utf8) == "edit two")
        #expect(
            fixture.fake.transferCalls.filter { $0.isUpload }.count == uploadsBefore,
            "dismiss sends nothing")
    }

    @Test("dismissing a question never dismisses a later save", arguments: [false, true])
    func laterSaveSurvivesDismissal(conflict: Bool) async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let coordinator = fixture.coordinator
        if conflict {
            _ = try await stageConflict(fixture, "first")
        } else {
            _ = try await coordinator.materialize(host: "build-box", remotePath: "/srv/app/main.rs")
            try Data("first".utf8).write(to: fixture.localCopyURL)
            await coordinator.noteLocalWrite(copyID: fixture.copyID)
        }
        let first = try #require(coordinator.pendingUploads.first)
        let later = Data("later".utf8)
        try later.write(to: fixture.localCopyURL, options: .atomic)
        await coordinator.noteLocalWrite(copyID: fixture.copyID)
        #expect(fixture.recorder.uploads == [first])
        if conflict {
            coordinator.resolveConflict(first.id, choice: .dismiss)
        } else {
            coordinator.dismissUpload(first)
        }
        let next = try #require(coordinator.pendingUploads.first)
        #expect(next.contentDigest == RemoteEditStore.sha256Hex(later))
        coordinator.dismissUpload(first)
        coordinator.upload(first)
        #expect(coordinator.uploadsInFlight.isEmpty)
        await waitUntil("new version offered separately") { fixture.recorder.uploads.count == 2 }
        #expect(fixture.recorder.uploads == [first, next])
        #expect(coordinator.pendingUploads == [next])
        #expect(coordinator.pendingConflicts.isEmpty && coordinator.approvedSnapshots.isEmpty)
        await fixture.store.finishManifestWrites()
        let reopened = RemoteEditStore(rootURL: fixture.root)
        #expect(reopened.copies[first.id]?.approvedDigest == first.contentDigest)
        #expect(fixture.fake.transferCalls.allSatisfy { !$0.isUpload })
        #expect(try Data(contentsOf: fixture.localCopyURL) == later)
    }

    @Test("a deleted remote is its own conflict wording")
    func remoteDeletedConflict() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)

        fixture.fake.lstatResults.removeValue(forKey: "/srv/app/main.rs")
        fixture.coordinator.upload(pending)
        await waitUntil("conflict presented") { !fixture.coordinator.pendingConflicts.isEmpty }
        let conflict = try #require(fixture.coordinator.pendingConflicts.first)
        #expect(conflict.remoteDeleted)
        #expect(conflict.remoteDescription == L10n.text("remoteEdit.conflict.deleted"))
    }

    @Test("a commit conflict keeps the approved snapshot and asks about the new remote version")
    func conflictDuringUpload() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let path = "/srv/app/main.rs"
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: path, line: 1, column: nil)
        try "approved".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        let remote = Guarded(wrappedValue: "remote v1")
        let local = fixture.localCopyURL
        fixture.fake.onTransfer = { call, _ in
            if call.isUpload {
                try "later save".write(to: local, atomically: true, encoding: .utf8)
                remote.wrappedValue = "remote v2"
                throw SFTPError.destinationConflict(path: path)
            }
            try remote.wrappedValue.write(toFile: call.localPath, atomically: true, encoding: .utf8)
        }
        fixture.coordinator.upload(pending)
        await waitUntil("commit conflict") { !fixture.coordinator.pendingConflicts.isEmpty }
        let conflict = try #require(fixture.coordinator.pendingConflicts.first)
        let snapshot = try #require(fixture.coordinator.approvedSnapshots[fixture.copyID])
        #expect(try String(contentsOf: snapshot, encoding: .utf8) == "approved")
        #expect(try String(contentsOf: local, encoding: .utf8) == "later save")
        #expect(fixture.coordinator.pendingUploads == [pending])
        #expect(fixture.store.copies[fixture.copyID]?.remoteDigest == pending.copy.remoteDigest)
        #expect(fixture.coordinator.uploadsInFlight.isEmpty)
        #expect(fixture.recorder.errors.isEmpty)

        fixture.fake.onTransfer = { _, _ in }
        fixture.coordinator.resolveConflict(conflict.id, choice: .uploadAnyway)
        await waitUntil("next save offered") {
            fixture.coordinator.pendingUploads.first?.contentDigest
                == RemoteEditStore.sha256Hex(Data("later save".utf8))
        }
        guard case .existing(_, let matches) = fixture.fake.editCondition else {
            Issue.record("Upload Anyway must check the version from the conflict")
            return
        }
        let probe = fixture.root.appendingPathComponent("probe")
        try "remote v2".write(to: probe, atomically: true, encoding: .utf8)
        #expect(matches(probe))
        #expect(!matches(local))
        #expect(fixture.fake.transferCalls.last?.localPath == snapshot.path)
        #expect(fixture.store.copies[fixture.copyID]?.remoteDigest == pending.contentDigest)
    }

    @Test("recreating a deleted target cannot replace a file that reappeared")
    func recreatedDuringUploadAnyway() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let path = "/srv/app/main.rs"
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: path, line: 1, column: nil)
        try "edit".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        fixture.fake.lstatResults[path] = nil
        fixture.coordinator.upload(try #require(fixture.coordinator.pendingUploads.first))
        await waitUntil("deleted") { fixture.coordinator.pendingConflicts.first?.remoteDeleted == true }
        let fake = fixture.fake
        fake.onTransfer = { [weak fake] call, _ in
            if call.isUpload {
                fake?.lstatResults[path] = SFTPAttributes(size: 3, modificationTime: 2000)
                throw SFTPError.destinationConflict(path: path)
            }
            try "new".write(toFile: call.localPath, atomically: true, encoding: .utf8)
        }
        fixture.coordinator.resolveConflict(fixture.copyID, choice: .uploadAnyway)
        await waitUntil("reappeared") { fixture.coordinator.pendingConflicts.first?.remoteDeleted == false }
        guard case .missing = fake.editCondition else {
            Issue.record("the approved recreation requires an absent target")
            return
        }
        #expect(fixture.coordinator.approvedSnapshots[fixture.copyID] != nil)
        #expect(fixture.store.copies[fixture.copyID]?.remoteMTime == 1000)
    }

    /// A lost connection may have cut the upload off anywhere, so the
    /// wording says the remote's state is not known rather than untouched.
    @Test("a failed upload keeps the decision open and says what is known of the remote")
    func uploadFailureWording() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)

        fixture.fake.onTransfer = { call, _ in
            if call.isUpload { throw SFTPError.transport(.connectionLost) }
            try "remote v1".write(toFile: call.localPath, atomically: true, encoding: .utf8)
        }
        fixture.coordinator.upload(pending)
        await waitUntil("error presented") { !fixture.recorder.errors.isEmpty }
        let message = try #require(fixture.recorder.errors.first)
        #expect(
            message
                == L10n.format(
                    "remoteEdit.uploadUncertain", "/srv/app/main.rs", "build-box",
                    SFTPBrowserModel.errorMessage(
                        .transport(.connectionLost), host: "build-box")))
        #expect(
            fixture.coordinator.pendingUploads.count == 1,
            "the decision is still owed — the upload can be asked for again")
    }

    @Test("same-size same-timestamp remote replacement requires a conflict decision")
    func remoteContentReplacementIsDetected() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        fixture.fake.onTransfer = { call, _ in
            if !call.isUpload { try "remote v2".write(toFile: call.localPath, atomically: true, encoding: .utf8) }
        }
        fixture.coordinator.upload(pending)
        await waitUntil("content conflict") { !fixture.coordinator.pendingConflicts.isEmpty }
        #expect(!fixture.fake.transferCalls.contains { $0.isUpload })
    }

    /// Remote editing shipped in 1.0.0, before digests were recorded: such a
    /// copy has only size and time, which miss a same-size rewrite within
    /// the second, so it takes the conflict decision docs/SECURITY.md
    /// promises instead of uploading over the remote unasked.
    @Test("a copy from before content digests asks for a conflict decision")
    func legacyCopyWithoutDigestAsksFirst() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        let copy = try #require(fixture.store.copies[fixture.copyID])
        fixture.store.updateRemoteStamp(copy, size: copy.remoteSize, mtime: copy.remoteMTime, digest: nil)
        #expect(fixture.store.copies[fixture.copyID]?.remoteDigest == nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        fixture.coordinator.upload(pending)
        await waitUntil("conflict") { !fixture.coordinator.pendingConflicts.isEmpty }
        #expect(!fixture.fake.transferCalls.contains { $0.isUpload })
        #expect(fixture.coordinator.pendingConflicts.first?.remoteDeleted == false)
    }

    /// The save panel's Replace is consent to replace the file with the
    /// copy. Removing it first and copying second lost it whenever the copy
    /// failed — here, a managed copy deleted while the conflict was shown.
    @Test("saving a copy elsewhere never removes the file it fails to replace")
    func saveElsewhereFailureKeepsExistingFile() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appendingPathComponent("journal")
        let existing = root.appendingPathComponent("backup.rs")
        try "USER-BACKUP".write(to: existing, atomically: true, encoding: .utf8)

        #expect(throws: (any Error).self) {
            try RemoteEditCoordinator.copyReplacing(
                root.appendingPathComponent("deleted.rs"), at: existing, journal: journal)
        }
        #expect((try? String(contentsOf: existing, encoding: .utf8)) == "USER-BACKUP")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path)) == ["backup.rs"])

        let edit = root.appendingPathComponent("edit.rs")
        try "EDIT".write(to: edit, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: edit.path)
        try RemoteEditCoordinator.copyReplacing(edit, at: existing, journal: journal)
        #expect((try? String(contentsOf: existing, encoding: .utf8)) == "EDIT")
        let mode = try FileManager.default.attributesOfItem(atPath: existing.path)[.posixPermissions] as? Int
        #expect(mode == 0o640)
        // The same file as its own destination is already saved.
        try RemoteEditCoordinator.copyReplacing(existing, at: existing, journal: journal)
        #expect((try? String(contentsOf: existing, encoding: .utf8)) == "EDIT")
        #expect(try FileManager.default.contentsOfDirectory(atPath: journal.path).isEmpty)
        #expect(
            (try? FileManager.default.contentsOfDirectory(atPath: root.path).sorted())
                == ["backup.rs", "edit.rs", "journal"])
    }

    @Test("approval snapshots a quit left behind are removed when the store opens")
    func staleApprovalSnapshotsAreRemoved() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-remote-edit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let approvals = root.appendingPathComponent(".approvals-2147483647-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: approvals, withIntermediateDirectories: true)
        try Data("a whole copy of a remote file".utf8)
            .write(to: approvals.appendingPathComponent(UUID().uuidString))
        let store = RemoteEditStore(rootURL: root)
        let sibling = RemoteEditStore(rootURL: root)
        #expect(store.approvalsURL != sibling.approvalsURL)
        try FileManager.default.createDirectory(at: store.approvalsURL, withIntermediateDirectories: true)
        await store.finishMaintenance()
        await sibling.finishMaintenance()
        #expect(!FileManager.default.fileExists(atPath: approvals.path))
        #expect(FileManager.default.fileExists(atPath: store.approvalsURL.path))
    }

    /// The store loads only when Remote Edit is first used; launch sweeps
    /// without it.
    @Test("a dead process's approval snapshots go at launch, without the store")
    func staleApprovalSnapshotsGoWithoutTheStore() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-remote-edit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let dead = root.appendingPathComponent(".approvals-2147483647-\(UUID().uuidString)")
        let live = root.appendingPathComponent(".approvals-\(getpid())-\(UUID().uuidString)")
        for folder in [dead, live] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        RemoteEditStore.removeAbandonedApprovalsNow(in: root)
        #expect(!FileManager.default.fileExists(atPath: dead.path))
        #expect(FileManager.default.fileExists(atPath: live.path))
    }

    /// The shared store's manifest is read ahead at launch; a store made
    /// afterwards uses that read only while the file is unchanged.
    @Test("a manifest read ahead is used only while the file is unchanged")
    func prefetchedManifestIsUsedOnlyWhenUnchanged() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-remote-edit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = RemoteEditStore(rootURL: root)
        _ = first.recordDownload(host: "box", remotePath: "/srv/a.txt", remoteSize: 1, remoteMTime: 1)
        await first.finishManifestWrites()
        RemoteEditStore.prefetchShared(rootURL: root)
        let reused = RemoteEditStore(rootURL: root)
        #expect(reused.copy(host: "box", remotePath: "/srv/a.txt") != nil)

        RemoteEditStore.prefetchShared(rootURL: root)
        try Data("[]".utf8).write(to: root.appendingPathComponent("manifest.json"))
        let reread = RemoteEditStore(rootURL: root)
        #expect(reread.copy(host: "box", remotePath: "/srv/a.txt") == nil, "the file changed: read again")
    }

    @Test("an edit after the prompt requires a fresh approval")
    func staleApprovalIsRejected() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "first edit".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        try "second edit".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        fixture.coordinator.upload(pending)
        #expect(!fixture.fake.transferCalls.contains { $0.isUpload })
        await waitUntil("fresh approval offered") {
            fixture.coordinator.pendingUploads.first?.contentDigest
                == RemoteEditStore.sha256Hex(Data("second edit".utf8))
        }
    }
}
