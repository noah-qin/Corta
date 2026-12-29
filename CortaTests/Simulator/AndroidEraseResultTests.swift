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
import CortaIPC
import Foundation
import Synchronization
import Testing

@testable import Corta

@MainActor
struct AndroidEraseResultTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("Sample.avd") }
    private let udid = "android:Sample"

    private func populate(_ files: [String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("path=\(directory.path)".utf8).write(to: root.appendingPathComponent("Sample.ini"))
        try Data("AvdId=Sample".utf8).write(to: directory.appendingPathComponent("config.ini"))
        for file in files where file != "config.ini" {
            let url = directory.appendingPathComponent(file)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.utf8).write(to: url)
        }
    }

    @Test func onlyExistingPatternsAtTheTopLevelAreRemoved() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let keep = ["config.ini", "userdata.img", "cache", "snapshots.bak", "other/cache.img", "Cache.img.bak2"]
        try populate(keep + ["userdata-qemu.img", "cache.img.qcow2", "encryptionkey.img.bak", "snapshots/a"])
        let removed = try await AndroidEmulatorManager.erase(udid: udid, avdRootOverride: root)
        #expect(removed == .removed)
        for name in ["userdata-qemu.img", "cache.img.qcow2", "encryptionkey.img.bak", "snapshots"] {
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path))
        }
        let empty = try await AndroidEmulatorManager.erase(udid: udid, avdRootOverride: root) { _ in
            Issue.record("No matching items should remain")
        }
        #expect(empty == .noMatches)
        for name in keep {
            let expected = name == "config.ini" ? "AvdId=Sample" : name
            #expect(try Data(contentsOf: directory.appendingPathComponent(name)) == Data(expected.utf8))
        }
    }

    @Test func missingDirectoryIsNotAnEmptyListing() async throws {
        let message = await SimulatorSidebarViewController.androidEraseMessage {
            try await AndroidEmulatorManager.erase(udid: udid, avdRootOverride: root) { _ in
                Issue.record("An unreadable directory must not trigger removal")
            }
        }
        #expect(message == L10n.text("simulator.sidebar.deviceErased.android.unreadable"))
    }

    @Test func partialRemovalReachesTheCallerWithoutRetries() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(["userdata-qemu.img", "cache.img", "config.ini"])
        let attempts = Mutex<[String]>([])
        let message = await SimulatorSidebarViewController.androidEraseMessage {
            try await AndroidEmulatorManager.erase(udid: udid, avdRootOverride: root) { item in
                attempts.withLock { $0.append(item.lastPathComponent) }
                if item.lastPathComponent == "cache.img" { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.removeItem(at: item)
            }
        }
        #expect(message == L10n.text("simulator.sidebar.deviceErased.android.partial"))
        let names = attempts.withLock { $0.sorted() }
        #expect(names == ["cache.img", "userdata-qemu.img"])
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(remaining.sorted() == ["cache.img", "config.ini"])
    }

    @Test func failedDirectoryRemovalCanStillChangeContents() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try populate(["snapshots/first", "snapshots/second"])
        let message = await SimulatorSidebarViewController.androidEraseMessage {
            try await AndroidEmulatorManager.erase(udid: udid, avdRootOverride: root) { item in
                try FileManager.default.removeItem(at: item.appendingPathComponent("first"))
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        #expect(message == L10n.text("simulator.sidebar.deviceErased.android.failed"))
        let snapshots = directory.appendingPathComponent("snapshots")
        #expect(try FileManager.default.contentsOfDirectory(atPath: snapshots.path) == ["second"])
    }

    @Test func callerDistinguishesSuccessNoMatchesAndUnknown() async {
        let removed = await SimulatorSidebarViewController.androidEraseMessage { .removed }
        let empty = await SimulatorSidebarViewController.androidEraseMessage { .noMatches }
        let missing = await SimulatorSidebarViewController.androidEraseMessage {
            throw CortaIPCError(code: "DEVICE_NOT_FOUND", message: "unresolved")
        }
        #expect(missing == L10n.text("simulator.sidebar.deviceErased.android.unreadable"))
        let unknown = await SimulatorSidebarViewController.androidEraseMessage { throw CocoaError(.fileReadUnknown) }
        #expect(removed == L10n.text("simulator.sidebar.deviceErased.android.removed"))
        #expect(empty == L10n.text("simulator.sidebar.deviceErased.android.empty"))
        #expect(unknown == L10n.text("simulator.sidebar.deviceErased.android"))
        #expect(Set([removed, empty, unknown]).count == 3)
    }

    @Test func cancellationDoesNothingAndConfirmationKeepsTheOriginalTarget() async throws {
        let sidebar = SimulatorSidebarViewController()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        sidebar.view = NSView()
        window.contentView = sidebar.view
        window.orderFront(nil)
        let target = CortaIPCDevice(
            udid: udid, name: "Sample", runtime: "35", state: "Shutdown", platform: "android")
        var calls: [String] = []
        for response: NSApplication.ModalResponse in [.alertSecondButtonReturn, .alertFirstButtonReturn] {
            sidebar.model.device = target
            sidebar.confirmErase(of: target) { calls.append($0.udid) }
            let sheet = try #require(window.attachedSheet)
            sidebar.model.device = nil
            window.endSheet(sheet, returnCode: response)
            await waitUntil("erase sheet dismissed") { window.attachedSheet == nil }
            if response == .alertSecondButtonReturn {
                #expect(calls.isEmpty)
            } else {
                await waitUntil("erase confirmed") { !calls.isEmpty }
                #expect(calls == [udid])
            }
        }
    }
}
