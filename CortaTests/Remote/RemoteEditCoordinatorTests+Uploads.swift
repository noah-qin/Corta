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
    @Test("Escape defers an edited file on both ordinary and protected hosts")
    func escapeDefersUpload() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "draft".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        for title in [nil, "Protected destination"] {
            let alert = RemoteEditCoordinator.RemoteEditPresenter.uploadAlert(pending, protected: title)
            let dismiss = try #require(alert.buttons.first { $0.title == L10n.text("remoteEdit.dismiss") })
            let upload = try #require(alert.buttons.first { $0.title == L10n.text("remoteEdit.upload") })
            #expect(dismiss.keyEquivalent == "\u{1B}")
            #expect(upload.keyEquivalent != "\u{1B}")
            if title != nil {
                #expect(upload.keyEquivalent.isEmpty)
                #expect(alert.window.defaultButtonCell == nil)
            }
        }
    }

    @Test("a new production rule or a cancelled save picker returns to the pending decision",
        arguments: [Question.upload, .overwrite, .saveCopy])
    func recheckPendingDecision(_ question: Question) async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let coordinator = fixture.coordinator
        let path = "/srv/app/main.rs"
        let copy = try await coordinator.materialize(host: "build-box", remotePath: path)
        let edit = Data("local edit".utf8)
        try edit.write(to: fixture.localCopyURL)
        await coordinator.noteLocalWrite(copyID: copy.id)
        let pending = try #require(coordinator.pendingUploads.first)
        let ordinary = try #require(ServerEnvironments("staging:build-box"))
        let production = try #require(ServerEnvironments("production:build-box"))
        var shown: [String?] = []
        func protection(_ host: String) -> String? {
            let rules = shown.isEmpty || question == .saveCopy ? ordinary : production
            return rules.destination(.connected(target: host, directory: nil)).uploadChallenge
        }
        func answer(_ label: String?) -> NSApplication.ModalResponse {
            shown.append(label)
            guard shown.count == 1 else { return .cancel }
            return question == .saveCopy ? .alertThirdButtonReturn : .alertFirstButtonReturn
        }
        if question == .upload {
            RemoteEditCoordinator.RemoteEditPresenter.decideUpload(
                pending, coordinator: coordinator, productionLabel: protection, answer: answer)
        } else {
            fixture.fake.lstatResults[path] = SFTPAttributes(size: 999, modificationTime: 5000)
            coordinator.upload(pending)
            await waitUntil("conflict") { coordinator.pendingConflicts.count == 1 }
            let conflict = try #require(coordinator.pendingConflicts.first)
            RemoteEditCoordinator.RemoteEditPresenter.decideConflict(
                conflict, coordinator: coordinator, productionLabel: protection, answer: answer, save: { nil })
        }
        try #require(shown.count == 2)
        #expect(shown[0] == nil)
        #expect((shown[1] == nil) == (question == .saveCopy))
        #expect(coordinator.pendingUploads.isEmpty && coordinator.pendingConflicts.isEmpty)
        #expect(coordinator.approvedSnapshots.isEmpty && coordinator.uploadsInFlight.isEmpty)
        #expect(fixture.fake.transferCalls.allSatisfy { !$0.isUpload })
        #expect(try Data(contentsOf: fixture.localCopyURL) == edit)
    }

    enum Question: Sendable { case upload, overwrite, saveCopy }

    @Test("an edit during preflight cannot replace the approved upload bytes")
    func uploadedBytesAreFrozen() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "approved".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.coordinator.pendingUploads.first)
        var uploaded: String?
        fixture.fake.onTransfer = { call, _ in
            if call.isUpload {
                uploaded = try String(contentsOfFile: call.localPath, encoding: .utf8)
            } else {
                try "remote v1".write(toFile: call.localPath, atomically: true, encoding: .utf8)
                try "later edit".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
            }
        }
        fixture.coordinator.upload(pending)
        await waitUntil("frozen upload and subsequent edit checked") {
            uploaded != nil
                && fixture.coordinator.pendingUploads.first?.contentDigest
                    == RemoteEditStore.sha256Hex(Data("later edit".utf8))
        }
        #expect(uploaded == "approved")
        #expect(
            fixture.coordinator.pendingUploads.first?.contentDigest
                == RemoteEditStore.sha256Hex(Data("later edit".utf8)))
    }

    @Test("a silent established connection releases the upload and offers a fresh retry")
    func silentUploadTimesOut() async throws {
        let fixture = try makeFixture(operationTimeout: .seconds(1) * testTimeoutScale)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.recorder.uploads.first)
        let prompts = fixture.recorder.uploads.count
        fixture.fake.lstatHangs = true
        fixture.coordinator.upload(pending)
        await waitUntil("silent upload times out and asks again") {
            fixture.fake.closed && fixture.recorder.uploads.count > prompts
                && !fixture.coordinator.uploadsInFlight.contains(fixture.copyID)
        }
        #expect(!fixture.recorder.errors.isEmpty)
        #expect(fixture.coordinator.approvedSnapshots[fixture.copyID] == nil)
        fixture.fake.lstatHangs = false
        fixture.fake.closed = false
        fixture.coordinator.upload(try #require(fixture.recorder.uploads.last))
        await waitUntil("retry uploads the approved snapshot") {
            fixture.fake.transferCalls.contains { $0.isUpload }
                && !fixture.coordinator.uploadsInFlight.contains(fixture.copyID)
        }
    }

    /// A failed upload left the edit pending with no prompt: later saves
    /// were swallowed (it was already pending) and nothing offered a retry.
    @Test("a failed upload asks again")
    func failedUploadAsksAgain() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        let pending = try #require(fixture.recorder.uploads.first)
        let content = "remote v1"
        fixture.fake.onTransfer = { call, _ in
            if call.isUpload { throw SFTPError.transport(.connectionLost) }
            try content.write(toFile: call.localPath, atomically: true, encoding: .utf8)
        }
        fixture.coordinator.upload(pending)
        await waitUntil("the upload failed and was asked again") {
            !fixture.recorder.errors.isEmpty && fixture.recorder.uploads.count == 2
        }
        #expect(fixture.coordinator.pendingUploads.count == 1)
        // Answered again, the retry goes through.
        fixture.fake.onTransfer = { call, _ in
            guard !call.isUpload else { return }
            try content.write(toFile: call.localPath, atomically: true, encoding: .utf8)
        }
        fixture.coordinator.upload(try #require(fixture.recorder.uploads.last))
        await waitUntil("the retry finished") { fixture.coordinator.pendingUploads.isEmpty }
    }

    /// The copy's content at a relaunch used to become the baseline, so an
    /// edit whose upload failed before the quit was never offered again.
    @Test("an edit never uploaded is pending when the copy is opened again")
    func unuploadedEditIsPendingOnReopen() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited, never uploaded".write(
            to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.store.finishManifestWrites()

        // A fresh run: a new coordinator over the same store.
        let recorder = Recorder()
        let coordinator = RemoteEditCoordinator(
            store: RemoteEditStore(rootURL: fixture.root), makeClient: { _ in fixture.fake },
            opener: { _, _, _ in true },
            presenter: .init(
                promptUpload: { recorder.uploads.append($0) },
                promptConflict: { recorder.conflicts.append($0) },
                showError: { recorder.errors.append($0) }))
        coordinator.openFileCommand = { "/bin/sh {file}" }
        _ = try await coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        #expect(recorder.uploads.count == 1)
        #expect(fixture.fake.transferCalls.filter { !$0.isUpload }.count == 1, "the copy is reused")
    }

    /// Dismiss means "not this edit": it must not be offered again on every
    /// open after a relaunch.
    @Test("a dismissed edit is not offered again when the copy is reopened")
    func dismissedEditStaysDismissedAcrossARelaunch() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        try "edited, then dismissed".write(to: fixture.localCopyURL, atomically: true, encoding: .utf8)
        await fixture.coordinator.noteLocalWrite(copyID: fixture.copyID)
        fixture.coordinator.dismissUpload(try #require(fixture.recorder.uploads.first))
        await fixture.coordinator.store.finishManifestWrites()

        let recorder = Recorder()
        let coordinator = RemoteEditCoordinator(
            store: RemoteEditStore(rootURL: fixture.root), makeClient: { _ in fixture.fake },
            opener: { _, _, _ in true },
            presenter: .init(
                promptUpload: { recorder.uploads.append($0) },
                promptConflict: { recorder.conflicts.append($0) },
                showError: { recorder.errors.append($0) }))
        coordinator.openFileCommand = { "/bin/sh {file}" }
        _ = try await coordinator.open(
            host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        #expect(recorder.uploads.isEmpty)
    }

    /// A copy the manifest no longer names may hold edits; the download used
    /// to refuse its path (policy `.fail`), and the file could not be opened.
    @Test("a copy missing from the manifest is kept aside, not overwritten")
    func orphanedCopyIsKeptAside() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let relative = RemoteEditStore.localRelativePath(host: "build-box", remotePath: "/srv/app/main.rs")
        let orphan = fixture.root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "local edits".write(to: orphan, atomically: true, encoding: .utf8)

        #expect(
            try await fixture.coordinator.open(
                host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
                == .opened)
        #expect(try String(contentsOf: orphan, encoding: .utf8) == "remote v1")
        let siblings = try FileManager.default.contentsOfDirectory(
            atPath: orphan.deletingLastPathComponent().path)
        let kept = try #require(siblings.first { $0.contains("(local copy ") })
        #expect(try String(
            contentsOf: orphan.deletingLastPathComponent().appendingPathComponent(kept),
            encoding: .utf8) == "local edits")
        #expect(fixture.recorder.errors.count == 1, "the user is told where it went")
    }

    @Test("a manifest from a newer Corta is not overwritten")
    func newerManifestIsPreserved() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("manifest.json")
        let newer = Data(#"{"version": 99, "copies": [], "future": true}"#.utf8)
        try newer.write(to: manifest)
        let store = RemoteEditStore(rootURL: root)
        #expect(store.preservesNewerManifest)
        store.recordDownload(host: "h", remotePath: "/p", remoteSize: 1, remoteMTime: 1)
        #expect(try Data(contentsOf: manifest) == newer)
    }

    @Test("managed copies and their manifest use owner-only modes")
    func managedCopyPermissions() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.coordinator.open(host: "build-box", remotePath: "/srv/app/main.rs", line: 1, column: nil)
        await fixture.coordinator.store.finishManifestWrites()
        for url in [fixture.localCopyURL, fixture.root.appendingPathComponent("manifest.json")] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: fixture.root.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
    }
}
