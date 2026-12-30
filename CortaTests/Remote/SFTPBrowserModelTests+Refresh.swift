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

import CortaSFTP
import Foundation
import Testing
@testable import Corta

/// A one-shot barrier for either a directory request or the coalescing clock.
@MainActor
private final class ListingGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    var entered: Bool { !waiting.isEmpty }

    func wait() async {
        if !opened { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        opened = true
        for continuation in waiting { continuation.resume() }
        waiting.removeAll()
    }
}

extension SFTPBrowserModelTests {
    @Test("a late upload never replaces a pending navigation")
    func navigationWins() async throws {
        let fake = FakeSFTPClient()
        let destination = "/srv/app/src"
        fake.listings["/srv/app"] = [makeEntry("same")]
        fake.listings[destination] = [makeEntry("same")]
        let model = await connectedModel(fake: fake)
        let gate = ListingGate()
        defer { gate.open(); model.disconnect() }
        fake.beforeListing = { _ in await gate.wait() }
        model.selection = ["same"]
        model.navigate(to: destination)
        await waitUntil("navigation entered client") { gate.entered }
        let navigation = try #require(model.loadTask)
        model.pathField = "/still typing"
        model.transferQueue.onUploadFinished?("/srv/app")
        #expect(!navigation.isCancelled)
        gate.open()
        await navigation.value
        #expect(model.currentPath == destination)
        #expect(model.selection.isEmpty)
        #expect(model.pathField == "/still typing")
        #expect(model.uploadRefresh == nil)
        #expect(fake.listingCalls == ["/srv/app", destination])
    }

    @Test("twelve uploads share one listing and publish the last file")
    func uploadBurst() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try (1...12).map { index in
            let file = directory.appendingPathComponent("\(index).txt")
            try Data("data".utf8).write(to: file)
            return file
        }
        let fake = FakeSFTPClient()
        fake.onTransfer = { [weak fake] call, _ in
            let name = (call.remotePath as NSString).lastPathComponent
            fake?.$listings.mutate { $0["/srv/app", default: []].append(makeEntry(name)) }
        }
        let model = await connectedModel(fake: fake)
        let clock = ListingGate()
        defer { clock.open(); model.disconnect() }
        model.waitForUploadBurst = { await clock.wait() }
        model.pathField = "/draft"
        #expect(model.upload(files))
        await waitUntil("all receipts before the clock fires") {
            clock.entered && model.transfers.filter(\.isFinished).count == files.count
        }
        #expect(model.transfers.allSatisfy { $0.fileReceipt?.bytesTransferred == 100 })
        #expect(fake.listingCalls == ["/srv/app"])
        clock.open()
        await model.uploadRefresh?.value
        await model.loadTask?.value
        #expect(fake.listingCalls == ["/srv/app", "/srv/app"])
        #expect(model.uploadRefresh == nil)
        #expect(model.pathField == "/draft")
        #expect(Set(model.listedEntries.map(\.name)) == Set(files.map(\.lastPathComponent)))
    }

    @Test("an upload during a refresh gets a trailing listing only in its directory")
    func trailingRefresh() async throws {
        let fake = FakeSFTPClient()
        let model = await connectedModel(fake: fake)
        let gate = ListingGate()
        defer { gate.open(); model.disconnect() }
        model.waitForUploadBurst = {}
        fake.beforeListing = { _ in await gate.wait() }
        model.transferQueue.onUploadFinished?("/other")
        #expect(model.uploadRefresh == nil)
        model.transferQueue.onUploadFinished?("/srv/app")
        await waitUntil("refresh entered client") { gate.entered }
        let first = try #require(model.loadTask)
        model.transferQueue.onUploadFinished?("/srv/app")
        #expect(!first.isCancelled)
        gate.open()
        await waitUntil("trailing refresh") { fake.listingCalls.count >= 3 && !model.isLoading }
        #expect(fake.listingCalls == Array(repeating: "/srv/app", count: 3))
    }

    @Test("old timers and callbacks cannot refresh a new connection at the same path")
    func staleUpload() async throws {
        let fake = FakeSFTPClient()
        let replacement = FakeSFTPClient()
        // The second server opens at the same path independently. A host
        // change must not rely on inheriting the first server's directory.
        replacement.realPathResult = "/srv/app"
        let model = SFTPBrowserModel(host: "one", startDirectory: "/srv/app") { host in
            host == "one" ? fake : replacement
        }
        model.connect()
        await waitUntil("first connection") { model.connectionState == .connected }
        let clock = ListingGate()
        defer { clock.open(); model.disconnect() }
        model.waitForUploadBurst = { await clock.wait() }
        let old = try #require(model.transferQueue.onUploadFinished)
        old("/srv/app")
        await waitUntil("pending timer") { clock.entered }
        let timer = try #require(model.uploadRefresh)
        model.changeHost()
        model.hostField = "two"
        model.connect()
        await waitUntil("reconnected") { model.connectionState == .connected }
        old("/srv/app")
        clock.open()
        await timer.value
        #expect(timer.isCancelled)
        #expect(model.uploadRefresh == nil)
        #expect(fake.listingCalls == ["/srv/app"])
        #expect(model.startDirectory == nil)
        #expect(replacement.listingCalls == ["/srv/app"])
    }

    @Test("a folder drop targets its own listing and navigation cancels a pending refresh")
    func uploadDestinations() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeSFTPClient()
        let model = await connectedModel(fake: fake)
        let clock = ListingGate()
        defer { clock.open(); model.disconnect() }
        model.waitForUploadBurst = { await clock.wait() }
        #expect(model.upload([directory], into: "/srv/app/src"))
        await waitUntil("folder dropped") { model.transfers.first?.isFinished == true }
        #expect(model.uploadRefresh == nil)
        #expect(model.upload([directory]))
        await waitUntil("current folder pending") { clock.entered }
        let timer = try #require(model.uploadRefresh)
        model.navigate(to: "/srv/app/src")
        clock.open()
        await timer.value
        await model.loadTask?.value
        #expect(timer.isCancelled)
        #expect(model.uploadRefresh == nil)
        #expect(fake.listingCalls == ["/srv/app", "/srv/app/src"])
    }

    @Test("failed and cancelled uploads never schedule a refresh", arguments: [true, false])
    func unsuccessfulUpload(cancel: Bool) async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fake = FakeSFTPClient()
        fake.onDirectoryTransfer = { _, _ in
            if cancel { throw SFTPError.cancelled }
            throw SFTPError.server(SFTPStatus(code: .permissionDenied))
        }
        let model = await connectedModel(fake: fake)
        defer { model.disconnect() }
        #expect(model.upload([directory]))
        await waitUntil("terminal transfer state") { model.transfers.first?.isFinished == true }
        #expect(model.uploadRefresh == nil)
        #expect(fake.listingCalls == ["/srv/app"])
    }
}
