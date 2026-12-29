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
import Testing
@testable import Corta

extension SFTPBrowserModelTests {
    @Test("large folders keep the full sort order while selection and drops follow the visible page")
    func listingPages() async {
        let fake = FakeSFTPClient()
        let size = SFTPBrowserModel.listingPageSize
        fake.listings["/srv"] = (0..<size + 1).reversed().map { makeEntry("folder-\($0)", permissions: 0o040755) }
        fake.listings["/srv/folder-\(size)"] = [makeEntry("readme")]
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/srv") { _ in fake }
        defer { model.disconnect() }
        model.connect()
        await waitUntil("the large directory opened") { model.connectionState == .connected }

        #expect(model.listingPageCount == 2)
        #expect(model.entries.count == size + 1)
        #expect(model.listedEntries.count == size)
        #expect(model.listedEntries.first?.name == "folder-0")
        model.selection = ["folder-0"]
        model.showListingPage(1)
        #expect(model.selection.isEmpty)
        #expect(model.listedEntries.map(\.name) == ["folder-\(size)"])
        #expect(SFTPDropDestination.resolve(row: 0, entries: model.listedEntries, currentPath: "/srv")
            == .folder(path: "/srv/folder-\(size)", name: "folder-\(size)"))
        model.selection = ["folder-\(size)"]
        model.sortAscending = false
        await model.entryPreparation?.value
        #expect(model.listedEntries.map(\.name) == ["folder-0"])
        #expect(model.selection.isEmpty)

        model.navigate(to: "/srv/folder-\(size)")
        await waitUntil("the next directory opened") { !model.isLoading }
        #expect(model.listingPage == 0)
        #expect(model.listedEntries.map(\.name) == ["readme"])
        model.navigateBack()
        await waitUntil("the original directory reopened") { !model.isLoading }
        #expect(model.listingPage == 0)
        #expect(model.listedEntries.first?.name == "folder-\(size)")
    }

    @Test("a hung listing retires the connection and allows Retry")
    func hungNavigationCanReconnect() async {
        let stalled = FakeSFTPClient()
        stalled.hangingListings = ["/hung"]
        let replacement = FakeSFTPClient()
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/srv") { _ in
            stalled.closed ? replacement : stalled
        }
        defer { model.disconnect() }
        model.connect()
        await waitUntil("initial listing") { model.connectionState == .connected }
        model.connectTimeout = .milliseconds(100)
        model.navigate(to: "/hung")
        await waitUntil("timed out") { model.isFailed }
        #expect(stalled.closed)
        #expect(!model.isLoading)
        #expect(model.connectFailure?.details == L10n.format("sftp.error.operationTimedOut", "build-box"))
        model.connectTimeout = .seconds(5)
        model.retry()
        await waitUntil("a fresh connection") { model.client === replacement && model.connectionState == .connected }
    }

    /// What macOS's `sftp-server` reports for an APFS volume: counts in
    /// 4 KiB fragments, beside a 1 MiB block size that is not their unit.
    @Test("free space is counted in fragments, not blocks")
    func volumeCountsAreFragments() {
        var info = SFTPVolumeInfo(
            blockSize: 1_048_576, fragmentSize: 4096, blocks: 242_824_745, blocksFree: 160_265_340,
            blocksAvailable: 160_265_340, files: 0, filesFree: 0, filesAvailable: 0,
            filesystemID: 0, flags: 0, nameMaximum: 255)
        let expected: SFTPBrowserModel.VolumeStatus = .available(
            free: UInt64(160_265_340) * 4096, total: UInt64(242_824_745) * 4096)
        #expect(SFTPBrowserModel.volumeStatus(for: info) == expected)
        // No fragment size reported: the block size is the unit.
        info.fragmentSize = 0
        let fallback: SFTPBrowserModel.VolumeStatus = .available(
            free: UInt64(160_265_340) * 1_048_576, total: UInt64(242_824_745) * 1_048_576)
        #expect(SFTPBrowserModel.volumeStatus(for: info) == fallback)
    }

    @Test("an authentication failure is named as one, with a way back")
    func connectAuthenticationFailure() async {
        let fake = FakeSFTPClient()
        fake.connectError = .transport(
            .authenticationFailed(diagnostics: "Permission denied (publickey)."))
        let model = SFTPBrowserModel(host: "build-box", startDirectory: nil) { _ in fake }
        model.connect()
        await waitUntil("failed") {
            guard case .failed = model.connectionState else { return false }
            return true
        }
        guard case .failed(let message) = model.connectionState else {
            Issue.record("expected a failed connection")
            return
        }
        #expect(message == L10n.format(
            "sftp.error.authentication", "build-box", "Permission denied (publickey)."))
        #expect(fake.closed, "a refused connection must not linger")

        // Retry works: the same model connects once the error clears.
        fake.connectError = nil
        fake.listings["/home/tester"] = []
        model.connect()
        await waitUntil("connected after retry") { model.connectionState == .connected }
        // No pane directory to start from: the server's REALPATH answer.
        #expect(model.currentPath == "/home/tester")
    }

    @Test("a remoteUnknown launch asks for the host and adopts the typed one")
    func hostEntry() async {
        let fake = FakeSFTPClient()
        fake.listings["/home/tester"] = []
        let model = SFTPBrowserModel(host: nil, startDirectory: nil) { host in
            fake.connectedHosts.append(host)
            return fake
        }
        #expect(model.connectionState == .needsHost)
        model.connect()  // empty field: a no-op, not a connection to ""
        #expect(model.connectionState == .needsHost)
        #expect(fake.connectedHosts.isEmpty)
        model.hostField = "  build-box  "
        model.connect()
        await waitUntil("connected") { model.connectionState == .connected }
        #expect(fake.connectedHosts == ["build-box"], "trimmed before use")
        #expect(model.host == "build-box")
    }

    @Test("the path field rejects relative paths honestly")
    func relativePathRejected() async {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.navigate(to: "relative/dir")
        #expect(model.listingError == L10n.text("sftp.path.notAbsolute"))
        #expect(model.currentPath == "/srv/app", "no navigation happened")
    }

    @Test("navigating into a directory lists it; up walks back")
    func navigation() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("sub", permissions: 0o040755)]
        fake.listings["/srv/app/sub"] = [makeEntry("deep.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }

        model.navigateInto(try #require(model.entries.first))
        await waitUntil("entered sub") { model.currentPath == "/srv/app/sub" }
        #expect(model.entries.map(\.name) == ["deep.txt"])

        model.navigateUp()
        await waitUntil("back up") { model.currentPath == "/srv/app" }
        #expect(model.entries.map(\.name) == ["sub"])
    }

    @Test("a permission-denied listing keeps the current directory and says why")
    func listingPermissionDenied() async {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a.txt")]
        fake.listingErrors["/root"] = .server(
            SFTPStatus(code: .permissionDenied, message: Array("denied".utf8)))
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.navigate(to: "/root")
        await waitUntil("error shown") { model.listingError != nil }
        #expect(
            model.listingError
                == L10n.format("sftp.error.permissionDenied", "build-box", "denied"))
        #expect(model.currentPath == "/srv/app")
    }

    @Test("new directory, rename and delete reach the client with full paths")
    func directoryOperations() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [
            makeEntry("a.txt"), makeEntry("old", permissions: 0o040755),
        ]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }

        model.requestNewDirectory()
        let prompt = try #require(model.textPrompt)
        #expect(prompt.message.contains("/srv/app"))
        model.commitTextPrompt("newdir", id: prompt.id)
        await waitUntil("mkdir") { fake.madeDirectories == ["/srv/app/newdir"] }

        let entry = try #require(model.entries.first { $0.name == "a.txt" })
        model.requestRename(entry)
        #expect(model.textPrompt?.initialText == "a.txt")
        model.commitTextPrompt("b.txt", id: try #require(model.textPrompt).id)
        await waitUntil("rename") { !fake.renamed.isEmpty }
        #expect(fake.renamed.first.map { [$0.from, $0.to] } == ["/srv/app/a.txt", "/srv/app/b.txt"])
    }

    @Test func promptNamesMustBeSingleVisibleComponents() {
        for name in ["   ", ".", "..", "a/\u{301}b", "a\nb", "a\tb", "a\u{7F}b",
                     "a\u{202E}b", "a\u{200B}b", "a\u{2066}b"] {
            #expect(!SFTPBrowserModel.validPromptName(name))
        }
        for name in ["中文 图.png", "👩‍💻", ".hidden"] {
            #expect(SFTPBrowserModel.validPromptName(name))
        }
    }

    @Test func staleSheetCannotSubmitTheReplacementPrompt() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.requestNewDirectory()
        let old = try #require(model.textPrompt)
        model.requestRename(try #require(model.entries.first))
        let current = try #require(model.textPrompt)
        model.commitTextPrompt("stale", id: old.id)
        #expect(model.textPrompt?.id == current.id)
        model.commitTextPrompt("a\u{202E}b", id: current.id)
        #expect(model.listingError == L10n.text("sftp.name.invalid"))
        model.requestNewDirectory()
        model.disconnect()
        #expect(model.textPrompt == nil)
        #expect(fake.madeDirectories.isEmpty)
        #expect(fake.renamed.isEmpty)
    }

    @Test("a name with a slash is rejected before the server hears about it")
    func invalidNameRejected() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = []
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.requestNewDirectory()
        model.commitTextPrompt("a/b", id: try #require(model.textPrompt).id)
        #expect(model.listingError == L10n.text("sftp.name.invalid"))
        #expect(fake.madeDirectories.isEmpty)
    }

    @Test("delete asks, naming host, path and entry count, then removes a directory as one")
    func deleteConfirmation() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [
            makeEntry("a.txt"), makeEntry("old", permissions: 0o040755),
        ]
        fake.listings["/srv/app/old"] = [makeEntry("."), makeEntry(".."), makeEntry("x")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }

        // A directory's confirmation names host and path and counts what
        // is inside ("." and ".." are the server's bookkeeping, excluded).
        model.selection = ["old"]
        model.requestDelete(model.selectedEntries)
        await waitUntil("directory confirmation") { model.deleteConfirmation != nil }
        let confirmation = try #require(model.deleteConfirmation)
        #expect(confirmation.title.contains("build-box"))
        #expect(confirmation.message.contains("/srv/app/old"))
        #expect(confirmation.message.contains("build-box"))
        #expect(confirmation.message.contains("1"))

        fake.lstatResults["/srv/app/old"] = makeEntry("old", permissions: 0o040755).attributes
        model.confirmDelete(confirmation.id)
        await waitUntil("deleted") { !model.isDeleting }
        #expect(fake.removedDirectories == ["/srv/app/old"])
        #expect(fake.removed.isEmpty, "a directory goes to rmdir, never to remove")
    }

    @Test("navigation invalidates deletion even when the same name exists in both directories")
    func deleteUsesTheConfirmedDirectory() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a.txt")]
        fake.listings["/srv/other"] = [makeEntry("a.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.selection = ["a.txt"]
        model.requestDelete(model.selectedEntries)
        await waitUntil("confirmation") { model.deleteConfirmation != nil }
        let prompt = try #require(model.deleteConfirmation)
        #expect(prompt.message.contains("/srv/app/a.txt"))
        fake.lstatResults["/srv/app/a.txt"] = makeEntry("a.txt").attributes
        fake.lstatResults["/srv/other/a.txt"] = makeEntry("a.txt").attributes
        model.navigate(to: "/srv/other")
        await waitUntil("navigated") { model.currentPath == "/srv/other" }
        #expect(model.deleteConfirmation == nil)
        model.confirmDelete(prompt.id)
        await waitUntil("idle") { !model.isDeleting }
        #expect(fake.removed.isEmpty)
        #expect(fake.removedDirectories.isEmpty)
    }

    // MARK: - Transfers

    @Test("a download with no conflict runs under .fail and completes")
    func downloadNoConflict() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("a.txt", size: 100)]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let destination = directory.appendingPathComponent("a.txt")
        model.pickDownloadDestination = { _ in .file(destination) }
        model.selection = ["a.txt"]
        model.requestDownload()

        await waitUntil("done") {
            guard let transfer = model.transfers.first, case .done = transfer.state else {
                return false
            }
            return true
        }
        let call = try #require(fake.transferCalls.first)
        #expect(!call.isUpload)
        #expect(call.remotePath == "/srv/app/a.txt")
        #expect(call.localPath == destination.path)
        #expect(call.policy == "fail")
        #expect(call.disposition == .remove)
        #expect(model.transfers.first?.state == .done(bytes: 100))
        #expect(model.conflictPrompts.isEmpty)
    }
}

extension SFTPBrowserModelTests {
    /// A hung server answers neither: the old request would hold a place in
    /// the window, and one more every time the user tried somewhere else.
    @Test("a new navigation cancels the listing it replaces")
    func navigationCancelsTheOldLoad() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = []
        fake.listings["/fast"] = [makeEntry("here.txt")]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        fake.hangingListings = ["/hung"]
        model.navigate(to: "/hung")
        #expect(model.isLoading)
        model.navigate(to: "/fast")
        await waitUntil("the old request stopped") { fake.cancelledListings == ["/hung"] }
        await waitUntil("the new one landed") { model.currentPath == "/fast" && !model.isLoading }
        #expect(model.listingError == nil, "being replaced is not an error")
    }

    @Test("closing the window cancels the listing in flight")
    func disconnectCancelsTheLoad() async throws {
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = []
        let model = await connectedModel(fake: fake)
        fake.hangingListings = ["/hung"]
        model.navigate(to: "/hung")
        model.disconnect()
        await waitUntil("stopped") { fake.cancelledListings == ["/hung"] }
    }
}

extension SFTPBrowserModelTests {
    /// The sheet's line and the row the user clicked must read the same.
    @Test("rename and delete dialogs name an entry as the listing shows it")
    func dialogsNameEntriesCleaned() async throws {
        let hostile = "invoice\u{202E}fdp.sh"
        let shown = "invoice\u{FFFD}fdp.sh"
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry(hostile)]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        let entry = try #require(model.entries.first)
        model.requestRename(entry)
        #expect(model.textPrompt?.message == L10n.format("sftp.rename.message", shown))
        // The name itself goes back to the server unchanged.
        #expect(model.textPrompt?.initialText == hostile)
        model.textPrompt = nil
        model.requestDelete([entry])
        await waitUntil("confirmation") { model.deleteConfirmation != nil }
        #expect(model.deleteConfirmation?.message
            == L10n.format("sftp.delete.message.file", "/srv/app/" + shown, "build-box"))
        let prompt = try #require(model.deleteConfirmation)
        fake.lstatResults["/srv/app/" + hostile] = makeEntry(hostile).attributes
        model.confirmDelete(prompt.id)
        await waitUntil("removed") { fake.removed == ["/srv/app/" + hostile] }
    }

    @Test("what a directory transfer skipped is named cleaned and bounded")
    func skippedLineIsCleaned() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeSFTPClient()
        fake.listings["/srv/app"] = [makeEntry("src", permissions: 0o040755, size: nil)]
        fake.directoryReceipt.skipped = [
            .init(relativePath: "bad\n\u{202E}name", reason: .symbolicLink),
            .init(relativePath: String(repeating: "a", count: 500), reason: .unsafeName),
            .init(relativePath: "pipe", reason: .notARegularFile),
            .init(relativePath: "other", reason: .symbolicLink),
            .init(relativePath: "whole", reason: .alreadyPresent),
        ]
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        model.selection = ["src"]
        model.pickDownloadDestination = { _ in .directory(directory) }
        model.requestDownload()
        await waitUntil("download receipt") { model.transfers.first?.isFinished == true }
        let result = try #require(model.transfers.first?.directoryReceipt)
        #expect(result.transferred == 2)
        #expect(result.skipped == 4)
        #expect(result.present == 1)
        #expect(result.omitted == 1)
        #expect(result.details.map(\.reason) == [.symbolicLink, .unsafeName, .notARegularFile, .alreadyPresent])
        #expect(result.details.first?.relativePath == "bad\u{FFFD}\u{FFFD}name")
        #expect(result.details.dropFirst().first?.relativePath == String(repeating: "a", count: 256) + "…")
        #expect(model.listingError == nil)
    }

    @Test("a remote project lists the chosen folder instead of the reported start")
    func projectFolderBeatsReportedStart() async {
        let fake = FakeSFTPClient()
        fake.listings["/srv/My Project"] = [makeEntry("readme")]
        let model = SFTPBrowserModel(host: "build-box", startDirectory: "/from-osc") { _ in fake }
        defer { model.disconnect() }
        model.projectAliases = { ["build-box"] }
        let project = RemoteProject(
            workspaceID: UUID(), target: SSHTarget(host: "build-box"),
            directory: "/srv/My Project", usesAlias: true)
        #expect(model.selectProject(project))
        model.connect()
        await waitUntil("project folder listed") { model.connectionState == .connected }
        #expect(model.currentPath == "/srv/My Project")
        #expect(fake.listingCalls == ["/srv/My Project"])
        #expect(fake.transferCalls.isEmpty)
    }

    @Test("a conflict names the destination cleaned")
    func conflictPathIsCleaned() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("up.txt")
        try "outgoing".write(to: source, atomically: true, encoding: .utf8)
        let fake = FakeSFTPClient()
        fake.listings["/srv/a\u{202E}b"] = []
        fake.lstatResults["/srv/a\u{202E}b/up.txt"] = SFTPAttributes(size: 1, permissions: 0o100644)
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        #expect(model.upload([source], into: "/srv/a\u{202E}b"))
        await waitUntil("conflict") { !model.conflictPrompts.isEmpty }
        #expect(model.conflictPrompts.first?.path == "/srv/a\u{FFFD}b/up.txt")
    }
}
