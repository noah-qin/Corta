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

// The v2 decoder required one of these two keys on every node, before
// filtering by version. It did not know about workspace IDs or cards.
private struct OldWindow: Decodable {
    var version: Int?
    var frame: WindowState.Frame
    var layout: Node

    struct Node: Decodable {
        private enum Keys: CodingKey { case pane, split }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            if values.contains(.pane) {
                _ = try values.decode(Leaf.self, forKey: .pane)
            } else {
                _ = try values.decode(Split.self, forKey: .split)
            }
        }
    }

    struct Leaf: Decodable {
        var directory: String?
        var presetName: String?
        var isFocused: Bool?
        var remote: PaneRemoteRestore?
    }

    struct Split: Decodable {
        var vertical: Bool
        var position: Double
        var first: Node
        var second: Node
    }
}

struct WorkspaceCompatibilityTests {
    @Test func mixedVersionsAndDowngradePreservation() throws {
        let store = SessionRestore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let leaf = PaneLayout.pane(
            directory: "/must-not-survive", presetName: "never", remote: .launcher,
            workspace: .init(id: UUID(), pending: .manualRemote(fallbackDirectory: "/tmp")))
        var state = WindowState(
            frame: .init(CGRect(x: 10, y: 30, width: 810, height: 600)),
            layout: .split(vertical: true, position: 0.5, first: leaf, second: .pane(directory: nil)))
        state.workspaceID = UUID()
        state.workspaceTabID = UUID()
        let current = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        #expect(!current.contains("never") && !current.contains("launcher") && !current.contains("must-not-survive"))
        let old = (0...2).map { current.replacingOccurrences(of: "\"version\":3", with: "\"version\":\($0)") }
        let mixed = Data(("[" + (old + [current]).joined(separator: ",") + "]").utf8)
        let legacy = try JSONDecoder().decode([OldWindow].self, from: mixed)
        #expect(legacy.filter { ($0.version ?? 0) <= 2 }.count == 3)
        #expect(legacy.contains { ($0.version ?? 0) > 2 })
        try PrivateFile.write(mixed, to: store.fileURL)
        let loaded = store.loadUnchecked()
        #expect(loaded.map(\.version) == [0, 1, 2, 3])
        #expect(loaded.prefix(3).allSatisfy { $0.workspaceID == nil && $0.layout.firstWorkspaceSlot == nil })
        #expect(loaded.last?.workspaceID == state.workspaceID)
        #expect(loaded.last?.layout.firstWorkspaceSlot?.pending == .manualRemote(fallbackDirectory: "/tmp"))
        #expect(!store.holdsNewerState())
        let future = Data(("[{\"version\":99,\"different\":true}," + current + "]").utf8)
        try PrivateFile.write(future, to: store.fileURL)
        #expect(store.loadUnchecked().count == 1)
        #expect(store.holdsNewerState())
        store.save([])
        #expect(try PrivateFile.read(store.fileURL) == future)
    }

    @Test func invalidCardCannotTurnIntoAShellOrDisappearFromDisk() throws {
        let store = SessionRestore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let raw = Data("""
            [{"version":3,"frame":{"x":0,"y":0,"width":640,"height":480},
              "layout":{"pane":{"pendingWorkspaceStart":{"kind":"future"}}}}]
            """.utf8)
        try PrivateFile.write(raw, to: store.fileURL)
        #expect(store.loadUnchecked().isEmpty)
        #expect(store.holdsNewerState())
        store.save([])
        #expect(try PrivateFile.read(store.fileURL) == raw)
        try store.preserveUnreadState()
        #expect(try PrivateFile.read(store.unreadRestoreURL) == raw)
        #expect(!store.holdsNewerState())
        store.save([])
        #expect(store.loadUnchecked().isEmpty)
        #expect(try PrivateFile.read(store.unreadRestoreURL) == raw)
    }
}
