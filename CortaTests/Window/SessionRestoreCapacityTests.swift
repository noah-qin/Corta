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

import CoreGraphics
import Foundation
import Testing

@testable import Corta

@Suite(.serialized)
struct SessionRestoreCapacityTests {
    private let store = SessionRestore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))

    private func state(_ index: Int) -> WindowState {
        var saved = WindowState(
            frame: .init(CGRect(x: 0, y: 0, width: 900, height: 560)),
            layout: .pane(directory: nil), tabGroupID: "group", tabIndex: index, isSelectedTab: index == 0)
        saved.id = "tab-\(index)"
        return saved
    }

    @Test func missingDirectoryRepairKeepsGroupedTabsAndPendingWorkspace() throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let slot = WorkspaceSlot(id: UUID(), pending: .manualRemote(fallbackDirectory: nil))
        // A pending workspace never persists a live directory. Exercise directory
        // repair on its local neighbour and verify both panes survive the reload.
        func layout(_ path: String?) -> PaneLayout {
            .split(
                vertical: true, position: 0.25,
                first: .pane(directory: nil, isFocused: true, workspace: slot),
                second: .pane(directory: path, presetName: "work"))
        }
        var selected = state(0)
        selected.layout = layout(store.directory.appendingPathComponent("removed").path)
        selected.workspaceID = UUID()
        selected.workspaceTabID = UUID()
        selected.customTabTitle = "构建"
        store.save([selected, state(1)])

        let reopened = SessionRestore(directory: store.directory)
        #expect(reopened.loadUnchecked() == [selected, state(1)])
        selected.layout = layout(nil)
        #expect(reopened.load() == [selected, state(1)])
    }

    @Test(arguments: [511, 512, 513], [false, true])
    func saveRespectsRestoreCapacity(count: Int, hasPrevious: Bool) throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let previous = hasPrevious ? [state(900)] : []
        if hasPrevious { store.save(previous) }
        let original = hasPrevious ? try Data(contentsOf: store.fileURL) : nil
        let states = (0..<count).map(state)
        #expect(try JSONEncoder().encode(states).count < SessionRestore.maximumStateBytes)
        store.save(states)

        let reader = SessionRestore(directory: store.directory)
        #expect(!reader.holdsNewerState())
        if count <= 512 {
            #expect(reader.loadUnchecked() == states)
            #expect(try reader.readRestoreDecision() == .restore(states))
        } else {
            #expect(reader.loadUnchecked() == previous)
            if let original {
                #expect(try Data(contentsOf: store.fileURL) == original)
            } else {
                #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
            }
            store.save([state(1)])
            #expect(reader.loadUnchecked() == [state(1)])
        }
    }

    @Test(arguments: [false, true])
    func encodedByteLimitIsInclusive(hasPrevious: Bool) throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var saved = state(0)
        saved.customTabTitle = ""
        let overhead = try JSONEncoder().encode([saved]).count
        let title = String(repeating: "x", count: SessionRestore.maximumStateBytes - overhead)
        if hasPrevious { store.save([state(1)]) }
        saved.customTabTitle = title + "x"
        #expect(try JSONEncoder().encode([saved]).count == SessionRestore.maximumStateBytes + 1)
        store.save([saved])
        if hasPrevious {
            #expect(store.loadUnchecked() == [state(1)])
        } else {
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        }

        saved.customTabTitle = title
        store.save([saved])
        #expect(try Data(contentsOf: store.fileURL).count == SessionRestore.maximumStateBytes)
        #expect(store.loadUnchecked() == [saved])
    }

    @Test func oversizedFileBlocksWritesUntilReadable() throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let oversized = Data(repeating: 32, count: SessionRestore.maximumStateBytes + 1)
        try PrivateFile.write(oversized, to: store.fileURL)
        #expect(throws: POSIXError(.EFBIG)) { try store.readRestoreDecision() }
        #expect(store.holdsNewerState())
        #expect(throws: POSIXError(.EFBIG)) { try store.preserveUnreadState() }
        store.save([state(0)])
        #expect(try Data(contentsOf: store.fileURL) == oversized)

        try PrivateFile.write(try JSONEncoder().encode([state(1)]), to: store.fileURL)
        #expect(try store.readRestoreDecision() == .restore([state(1)]))
        #expect(!store.holdsNewerState())
    }

    @Test(arguments: [false, true])
    func unreadEntriesSurviveFailedPreservationAndRetry(mixed: Bool) throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let count = mixed ? 2 : RestoreArchive.maximumStates + 1
        let states = (0..<count).map(state)
        var entries = try states.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        if mixed {
            entries.insert(#"{"version":99,"future":true}"#, at: 1)
            entries.insert(#"{"version":3,"frame":false}"#, at: 2)
        }
        let original = Data(("[" + entries.joined(separator: ",") + "]").utf8)
        try PrivateFile.write(original, to: store.fileURL)
        let readable = Array(states.prefix(RestoreArchive.maximumStates))
        #expect(try store.readRestoreDecision() == .restore(readable))
        #expect(store.holdsNewerState())

        // A directory at the backup path prevents the atomic rename.
        try PrivateFile.createDirectory(at: store.unreadRestoreURL)
        #expect(throws: (any Error).self) { try store.preserveUnreadState() }
        store.save([state(900)])
        #expect(try Data(contentsOf: store.fileURL) == original)

        try FileManager.default.removeItem(at: store.unreadRestoreURL)
        try store.preserveUnreadState()
        #expect(try Data(contentsOf: store.unreadRestoreURL) == original)
        #expect(store.loadUnchecked() == readable)
        #expect(!store.holdsNewerState())
        store.save([state(900)])
        #expect(store.loadUnchecked() == [state(900)])
        #expect(try Data(contentsOf: store.unreadRestoreURL) == original)
    }

    @Test("multi-window grouped restore preserves order, ratios, focus, titles, and pending workspace")
    @MainActor func multiWindowGroupedRestorePreservesOrderRatiosFocusAndPendingWorkspace() throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let slot = WorkspaceSlot(
            id: UUID(), pending: .localDirectory("/no/such/workspace-dir"), startsLocalShell: false)
        let missingDir = store.directory.appendingPathComponent("missing-pane").path
        let firstFrame = WindowState.Frame(CGRect(x: 40, y: 50, width: 960, height: 600))
        let secondFrame = WindowState.Frame(CGRect(x: 120, y: 80, width: 840, height: 520))

        var tabTwo = WindowState(
            frame: firstFrame,
            layout: .split(
                vertical: true, position: 0.35,
                first: .pane(directory: "/tmp", isFocused: false),
                second: .pane(directory: missingDir, isFocused: true, workspace: slot)),
            tabGroupID: "shared-group", tabIndex: 1, isSelectedTab: true)
        tabTwo.customTabTitle = "Build"
        var tabOne = WindowState(
            frame: firstFrame, layout: .pane(directory: "/tmp", isFocused: true),
            tabGroupID: "shared-group", tabIndex: 0, isSelectedTab: false)
        tabOne.customTabTitle = "Logs"
        var otherWindow = WindowState(
            frame: secondFrame,
            layout: .split(
                vertical: false, position: 0.65,
                first: .pane(directory: "/tmp", isFocused: false),
                second: .pane(directory: nil, isFocused: true)),
            tabGroupID: "shared-group", tabIndex: 0, isSelectedTab: true)
        otherWindow.customTabTitle = "Scratch"

        store.save([tabTwo, otherWindow, tabOne])
        let groups = AppDelegate.restoredWindows(SessionRestore(directory: store.directory).load())
        try #require(groups.count == 2)
        #expect(groups[0].map(\.customTabTitle) == ["Logs", "Build"])
        #expect(groups[0].map(\.isSelectedTab) == [false, true])
        #expect(groups[0][1].layout == .split(
            vertical: true, position: 0.35,
            first: .pane(directory: "/tmp", isFocused: false),
            second: .pane(directory: nil, isFocused: true, workspace: slot)))
        #expect(groups[1] == [otherWindow])
    }

    @Test("corrupt or future state files block writes until preserved", arguments: [
        "{truncated",
        "",
        #"{"version":3}"#,
        #"[{"version":999,"frame":{"x":0,"y":0,"width":900,"height":560},"layout":{"pane":{}}}]"#,
    ])
    func corruptOrFutureStateBlocksSaveUntilPreserved(_ raw: String) throws {
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let unread = Data(raw.utf8)
        try PrivateFile.write(unread, to: store.fileURL)

        let reader = SessionRestore(directory: store.directory)
        #expect(reader.load().isEmpty)
        #expect(reader.decideRestore() == .nothingToRestore)
        #expect(reader.holdsNewerState())

        reader.save([state(0)])
        #expect(try Data(contentsOf: store.fileURL) == unread)

        try reader.preserveUnreadState()
        #expect(try Data(contentsOf: store.unreadRestoreURL) == unread)
        #expect(!reader.holdsNewerState())
        reader.save([state(0)])
        #expect(reader.loadUnchecked() == [state(0)])
        #expect(try Data(contentsOf: store.unreadRestoreURL) == unread)
    }
}
