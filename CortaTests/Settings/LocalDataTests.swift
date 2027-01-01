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
import SwiftUI
import Testing
@testable import Corta

extension SettingsModelTests {
    @Test("Empty, loading, cancelled and incomplete scans do not offer unsafe cleanup")
    func localDataStates() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = SettingsModel()
        let store = RemoteEditStore(rootURL: root)
        model.remoteStore = store
        model.dropRoots = [root.appendingPathComponent("missing")]
        model.refreshLocalData()
        #expect(model.remoteMeasuring)
        #expect(model.remoteInventory == nil)
        model.cancelLocalData()
        model.refreshLocalData()
        await model.remoteTask?.value
        await model.droppedTask?.value
        #expect(model.remoteInventory?.count == 0)
        #expect(model.droppedCopiesStatus.message == SettingsModel.usage(0, bytes: 0))
        let invalid = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: invalid, withDestinationURL: root)
        model.dropRoots = [invalid]
        try Data("invalid".utf8).write(to: root.appendingPathComponent("manifest.json"))
        model.refreshLocalData()
        await model.remoteTask?.value
        await model.droppedTask?.value
        #expect(model.droppedCopiesStatus.kind == .failed)
        #expect(model.remoteSummary == L10n.text("settings.copies.unknown"))
        #expect(model.remoteInventory == nil)
    }

    @Test("droppedCopiesStatus fails safely on unreadable root without deleting files and recovers")
    func droppedCopiesPermissionDeniedFailsSafelyAndRecovers() async throws {
        let root = try makeTempDirectory()
        let dropRoot = root.appendingPathComponent("drops", isDirectory: true)
        defer {
            chmod(dropRoot.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        let sampleDir = dropRoot.appendingPathComponent("drop-1", isDirectory: true)
        try FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)
        let sampleFile = sampleDir.appendingPathComponent("payload.txt")
        let payload = Data("hello-drop".utf8)
        try payload.write(to: sampleFile)

        let store = ConfigurationStore(fileURL: root.appendingPathComponent("config"), retryDelay: 60)
        let model = SettingsModel(store: store)
        model.dropRoots = [dropRoot]
        model.refreshDroppedCopiesStatus()
        await model.droppedTask?.value
        #expect(model.droppedCopiesStatus.kind == .none)
        #expect(model.droppedCopiesStatus.actionTitle == L10n.text("settings.action.cleanNow"))
        let expectedUsage = model.droppedCopiesStatus.message

        try #require(chmod(dropRoot.path, 0o000) == 0)
        model.refreshDroppedCopiesStatus()
        await model.droppedTask?.value
        #expect(model.droppedCopiesStatus.kind == .failed)
        #expect(model.droppedCopiesStatus.message == L10n.text("settings.copies.unknown"))
        #expect(model.droppedCopiesStatus.actionTitle == nil)

        try #require(chmod(dropRoot.path, 0o700) == 0)
        #expect(try Data(contentsOf: sampleFile) == payload)
        model.refreshDroppedCopiesStatus()
        await model.droppedTask?.value
        #expect(model.droppedCopiesStatus.kind == .none)
        #expect(model.droppedCopiesStatus.message == expectedUsage)
        #expect(model.droppedCopiesStatus.actionTitle == L10n.text("settings.action.cleanNow"))
    }
}

extension SettingsPageTests {
    @Test("Local Data renders in Settings and Command-R refreshes the displayed counts")
    func localDataKeyboard() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = SettingsWindowController()
        let model = controller.model
        let store = RemoteEditStore(rootURL: root)
        model.remoteStore = store
        model.dropRoots = [root.appendingPathComponent("drops")]
        controller.navigation.go(to: .privacy)
        let window = try #require(controller.window)
        defer { window.close() }
        window.setContentSize(NSSize(width: 940, height: 1000))
        window.appearance = NSAppearance(named: .aqua)
        let frame = try #require(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        await model.remoteTask?.value
        #expect(model.remoteInventory?.count == 0)
        try await captureLocalData(frame, name: "empty")
        model.refreshLocalData()
        model.cancelLocalData()
        #expect(model.remoteMeasuring)
        try await captureLocalData(frame, name: "measuring")
        try stageLocalFiles(store)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "r",
            charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15))
        #expect(window.performKeyEquivalent(with: event))
        await model.remoteTask?.value
        let preview = try #require(model.remoteInventory)
        #expect(preview.count == 2 && preview.pending == 1)
        try await captureLocalData(frame, name: "preview")
        try await exerciseConfirmation(model, preview: preview)
        await model.remoteTask?.value
        #expect(model.remoteResult?.count == 1 && model.remoteInventory?.pending == 1)
        try await captureLocalData(frame, name: "complete")
        model.dropRoots = [root.appendingPathComponent("manifest.json")]
        model.refreshLocalData()
        await model.remoteTask?.value
        await model.droppedTask?.value
        #expect(model.droppedCopiesStatus.kind == .failed && model.remoteInventory?.count == 1)
        try await captureLocalData(frame, name: "partial")
        #expect(SettingsView.Category.privacy.matches(L10n.text("settings.label.remoteCopies")))
    }

    private func exerciseConfirmation(_ model: SettingsModel, preview: RemoteEditStore.Inventory) async throws {
        // Mount the alert's actual actions in a hidden host. No sheet or
        // application-modal dialog is needed to exercise the two outcomes.
        let section = LocalDataSection(model: model)
        let actions = section.confirmationActions(preview)
        let view = HStack {
            actions.clean.keyboardShortcut("k")
            actions.cancel.keyboardShortcut("j")
        }
        let host = NSWindow(contentViewController: NSHostingController(rootView: view))
        host.isReleasedWhenClosed = false
        defer { host.close() }
        host.setContentSize(NSSize(width: 550, height: 80))
        let root = try #require(host.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        try await captureLocalData(root, name: "review")
        func press(_ key: String, code: UInt16) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: host.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            try #require(host.performKeyEquivalent(with: event))
        }
        try press("j", code: 38)
        #expect(!model.remoteCleaning && model.remoteResult == nil)
        #expect(model.remoteInventory?.count == 2)
        try press("k", code: 40)
    }

    private func stageLocalFiles(_ store: RemoteEditStore) throws {
        for name in ["unchanged", "edited"] {
            let copy = store.recordDownload(
                host: "box", remotePath: "/" + name, remoteSize: 4, remoteMTime: 1,
                remoteDigest: RemoteEditStore.sha256Hex(Data("base".utf8)))
            try store.secureCopy(at: store.localURL(for: copy))
            try Data((name == "edited" ? "edit" : "base").utf8).write(to: store.localURL(for: copy))
        }
    }

    private func captureLocalData(_ frame: NSView, name: String) async throws {
        try await Task.sleep(for: .milliseconds(100))
        frame.layoutSubtreeIfNeeded()
        let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        Attachment.record(data, named: "local-data-\(name).png")
    }
}

extension SettingsPageTests {
    @Test func revealOnlyRequestsExistingLocations() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a", isDirectory: true)
        let b = root.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        var requests: [[URL]] = []
        let model = SettingsModel()
        model.revealCopies([]) { requests.append($0) }
        #expect(requests.isEmpty)
        model.revealCopies([a, b]) { requests.append($0) }
        try FileManager.default.removeItem(at: b)
        model.revealCopies([a, b]) { requests.append($0) }
        model.revealCopies([a.appendingPathComponent("missing")]) { requests.append($0) }
        #expect(requests.map { $0.map(\.path) } == [[b.path], [root.path]])
    }
}
