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
import Testing

@testable import Corta

@MainActor
struct SSHAskpassCancellationTests {
    /// No real sheets or clients. AppKit's completion can be held past
    /// dismissal and delivered again after a new attempt starts.
    @MainActor
    private final class Parent: NSPanel {
        var dismissals = 0

        override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
            dismissals += 1
        }
    }

    @MainActor
    private final class Browser {
        let window = Parent()
        let model = SFTPBrowserModel(host: "same.invalid", startDirectory: nil)
        var clients: [FakeSFTPClient] = []
        var prompts: [SSHAskpassBroker.Prompter] = []
        var completions: [@MainActor (NSApplication.ModalResponse) -> Void] = []
        var replies: [String?] = []
        var abandoned = 0

        init() {
            window.isReleasedWhenClosed = false
            window.title = "same.invalid"
            model.makeClient = { [weak self] _, prompt in
                let client = FakeSFTPClient()
                client.connectHangs = true
                self?.clients.append(client)
                self?.prompts.append(prompt)
                return client
            }
            model.presentQuestion = { [weak self] _ in
                guard let self else { return nil }
                let result = await SSHAskpassPrompter.sheetResponse(NSPanel(), on: window) { completion in
                    self.completions.append(completion)
                }
                return result == .OK ? "accepted" : nil
            }
            model.onHostAbandoned = { [weak self] _ in self?.abandoned += 1 }
        }

        @discardableResult
        func start() async throws -> Task<Void, Never> {
            model.connect()
            let prompt = try #require(prompts.last)
            let count = completions.count
            let task = Task {
                let reply = await prompt(.init(
                    question: .secret, host: "same.invalid", prompt: "", refusalEndsConnection: true))
                replies.append(reply)
            }
            await waitUntil("question presented") { self.completions.count > count }
            try #require(completions.count == count + 1)
            return task
        }

        func expectWaiting() {
            #expect(model.connectionState == .connecting)
            #expect(model.isAskingHost("same.invalid"))
            #expect(model.client === clients.last)
            #expect(clients.last?.closed == false)
            #expect(replies.isEmpty)
            #expect(abandoned == 0)
        }

        func close() {
            model.disconnect()
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        }
    }

    @Test("refusal ends only the owning browser in either presentation order", arguments: [false, true])
    func sameName(reverse: Bool) async throws {
        let first = Browser(), second = Browser()
        defer { first.close(); second.close() }
        // Synthetic target keys are decoded without checking any files.
        first.model.host = "same.invalid -i /synthetic/first"
        second.model.host = "same.invalid -i /synthetic/second"
        try await first.start()
        #expect(!second.model.isAskingHost("same.invalid"))
        try await second.start()
        let (owner, peer) = reverse ? (second, first) : (first, second)
        owner.expectWaiting()
        peer.expectWaiting()
        owner.completions[0](.cancel)
        owner.completions[0](.cancel)
        await waitUntil("owner refused") { !owner.replies.isEmpty }
        #expect(owner.model.connectionState == .needsHost)
        #expect(!owner.model.isAskingHost("same.invalid"))
        #expect(owner.clients[0].closed)
        #expect(owner.abandoned == 1)
        peer.expectWaiting()
        peer.completions[0](.OK)
        await waitUntil("peer answered") { !peer.replies.isEmpty }
        #expect(owner.replies == [nil])
        #expect(peer.replies == ["accepted"])
        #expect(peer.abandoned == 0)
        #expect(!peer.model.isAskingHost("same.invalid"))
    }

    @Test("closing one parent and cancelling its task cannot finish a peer")
    func closeParent() async throws {
        let owner = Browser(), peer = Browser()
        defer { peer.close() }
        let task = try await owner.start()
        try await peer.start()
        owner.close()
        await waitUntil("closed without AppKit completion") { !owner.replies.isEmpty }
        task.cancel()
        owner.completions[0](.OK)
        #expect(owner.window.dismissals == 1)
        #expect(owner.clients[0].closed)
        #expect(owner.replies == [nil])
        #expect(owner.abandoned == 0)
        peer.expectWaiting()
        peer.completions[0](.cancel)
        await waitUntil("peer refused") { !peer.replies.isEmpty }
        #expect(peer.replies == [nil])
        #expect(peer.abandoned == 1)
    }

    @Test("a withdrawn question ends once without refusing the connection")
    func withdrawn() async throws {
        let browser = Browser()
        defer { browser.close() }
        let task = try await browser.start()
        task.cancel()
        task.cancel()
        await waitUntil("question withdrawn") { !browser.replies.isEmpty }
        browser.completions[0](.cancel)
        #expect(browser.window.dismissals == 1)
        #expect(browser.replies == [nil])
        #expect(browser.abandoned == 0)
        #expect(browser.model.connectionState == .connecting)
        #expect(!browser.model.isAskingHost("same.invalid"))
        #expect(!browser.clients[0].closed)
    }

    @Test("a late answer and a stale grant cannot affect a same-name retry", arguments: [false, true])
    func retry(accepted: Bool) async throws {
        let browser = Browser()
        defer { browser.close() }
        try await browser.start()
        browser.model.cancelConnect()
        try await browser.start()
        browser.completions[0](accepted ? .OK : .cancel)
        await waitUntil("old answer returned") { !browser.replies.isEmpty }
        browser.model.presentQuestion = { _ in
            Issue.record("a previous grant presented another question")
            return "unexpected"
        }
        let stale = await browser.prompts[0](.init(
            question: .secret, host: "same.invalid", prompt: "", refusalEndsConnection: true))
        #expect(stale == nil)
        #expect(browser.completions.count == 2)
        #expect(browser.model.connectionState == .connecting)
        #expect(browser.model.isAskingHost("same.invalid"))
        #expect(browser.clients[0].closed)
        #expect(!browser.clients[1].closed)
        #expect(browser.abandoned == 1)
        browser.completions[0](.cancel)
        browser.completions[1](.OK)
        await waitUntil("retry answered") { browser.replies.count == 2 }
        #expect(browser.replies == [nil, "accepted"])
        #expect(browser.abandoned == 1)
        #expect(!browser.model.isAskingHost("same.invalid"))
    }
}
