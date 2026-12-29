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
import Testing

@testable import Corta

struct WorkspaceStoreTests {
    private let store = WorkspaceStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID())"))

    private func removeFixture() { try? FileManager.default.removeItem(at: store.directory) }

    @Test func bookmarkSuggestsMovedFolderWithoutRewritingTheWorkspace() throws {
        defer { removeFixture() }
        let folder = store.directory.appendingPathComponent("project", isDirectory: true)
        let moved = store.directory.appendingPathComponent("new", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var record = example()
        record.tabs[0].layout = .pane(.init(isFocused: true, start: .localDirectory(folder.path)))
        let saved = try store.replace([record], reviewing: store.load())
        let original = try PrivateFile.read(store.fileURL)
        WorkspaceStore.bookmarkQueue.sync {}
        try FileManager.default.moveItem(at: folder, to: moved)
        let hint = try #require(store.movedFolder(for: folder.path))
        #expect(URL(fileURLWithPath: hint).resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path)
        #expect(try PrivateFile.read(store.fileURL) == original)
        _ = try store.replace([], reviewing: saved)
        WorkspaceStore.bookmarkQueue.sync {}
        #expect(store.movedFolder(for: folder.path) == nil)
    }

    private func example(_ name: String = "Dev") -> Workspace {
        Workspace(
            name: name, size: .init(width: 893.5, height: 559),
            tabs: [
                WorkspaceTab(customTitle: "Development", layout: .split(
                    vertical: true, position: 0.382,
                    first: .pane(.init(isFocused: true, start: .localDirectory("/tmp/示例"))),
                    second: .pane(.init(isFocused: false, start: .manualRemote(fallbackDirectory: nil))))),
                WorkspaceTab(layout: .pane(.init(isFocused: true, start: .manualPreset(fallbackDirectory: "/tmp")))),
            ], selectedTabIndex: 1)
    }

    @Test func ownerOnlyRoundTripAndNoLiveMetadata() throws {
        defer { removeFixture() }
        let stage = try #require(AppPaths.stageDirectory)
        #expect(WorkspaceStore().fileURL == stage.appendingPathComponent("ApplicationSupport/workspaces.json"))
        let empty = store.load()
        #expect(empty.isWritable && empty.records.isEmpty)
        let saved = try store.replace([example()], reviewing: empty)
        #expect(store.load() == saved)
        for (url, mode) in [(store.directory, 0o700), (store.fileURL, 0o600)] {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(info[.posixPermissions] as? Int == mode)
        }
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for key in ["x", "y", "frame", "screen", "presetName", "shell", "environment", "arguments", "history",
                    "target", "host", "remoteContext", "command", "draft", "selection", "zoom", "scrollback"] {
            #expect(!text.contains("\"\(key)\""))
        }
        #expect(text.contains("示例"))
        #expect(text.contains("\"kind\":\"remote\""))
        #expect(text.contains("\"kind\":\"preset\""))
    }

    @Test func invalidSizeIdentitiesAndPathsRejectTheWholeEdit() throws {
        defer { removeFixture() }
        let saved = try store.replace([example()], reviewing: store.load())
        let bytes = try PrivateFile.read(store.fileURL)
        var invalid = example()
        invalid.tabs.append(invalid.tabs[0])
        #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([invalid], reviewing: saved) }
        invalid = example()
        invalid.selectedTabIndex = 2
        #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([invalid], reviewing: saved) }
        for width in [0.0, -.infinity, .nan, 1e308, Workspace.Size.maximumDimension + 1] {
            invalid = example()
            invalid.size.width = width
            #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([invalid], reviewing: saved) }
        }
        invalid = example()
        invalid.size.height = Workspace.Size.maximumDimension + 1
        #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([invalid], reviewing: saved) }
        for path in ["", "relative", "~/source", "/tmp\0dir", "/tmp/\u{202e}foo", "/tmp/../etc", "/tmp/./x"] {
            invalid = example()
            invalid.tabs[0].layout = .pane(.init(isFocused: true, start: .localDirectory(path)))
            #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([invalid], reviewing: saved) }
        }
        #expect(throws: WorkspaceStore.Failure.duplicateName) {
            try store.replace([example(), example("dev")], reviewing: saved)
        }
        #expect(try PrivateFile.read(store.fileURL) == bytes)
    }

    @Test func nameByteLimitRejectsTheWholeEditWithoutTruncation() throws {
        defer { removeFixture() }
        let name = String(repeating: "界", count: 170) + "ab"
        let saved = try store.replace([example(name)], reviewing: store.load())
        #expect(store.load().records.first?.name == name)
        #expect(throws: WorkspaceStore.Failure.invalid) {
            try store.replace([example(name + "c")], reviewing: saved)
        }
        #expect(store.load() == saved)
    }

    @Test func lateLayoutWritesRespectRenamesAndCannotResurrectRemovedRecords() throws {
        defer { removeFixture() }
        let original = example("Dev")
        let neighbor = example("Dev 2")
        let saved = try store.replace([original, neighbor], reviewing: store.load())
        var renamed = original
        renamed.name = "Dev 1"
        let other = WorkspaceStore(directory: store.directory)
        _ = try other.replace([renamed, neighbor], reviewing: saved)
        #expect(throws: WorkspaceStore.Failure.stale) { try store.replace([], reviewing: saved) }

        var delayed = original
        delayed.tabs[0].customTitle = "Updated"
        let written = try #require(try store.updateRecord(original.id) { _ in delayed })
        delayed.name = renamed.name
        #expect(other.load().records == [delayed, neighbor])
        let remaining = try other.replace([neighbor], reviewing: written)
        let late = try store.updateRecord(original.id) { _ in original }
        #expect(late == nil && store.load() == remaining)
    }

    @Test func unicodeDuplicatesUseTheSameRuleAtLoadAndSave() throws {
        defer { removeFixture() }
        for (first, second) in [("Straße", "STRASSE"), ("Σ", "ς"), ("ﬀ", "ff"), ("É", "e\u{301}")] {
            let pair = [example(first), example(second)]
            #expect(throws: WorkspaceStore.Failure.duplicateName) {
                try store.replace(pair, reviewing: .init())
            }
            let entries = try JSONEncoder().encode(pair + [example("Docs")])
            let original = Data(#"{"version":1,"workspaces":\#(String(decoding: entries, as: UTF8.self))}"#.utf8)
            try PrivateFile.write(original, to: store.fileURL)
            let loaded = store.load()
            #expect(loaded.records.map(\.name) == ["Docs"])
            #expect(loaded.problems.map(\.failure) == [.duplicateName, .duplicateName])
            #expect(!loaded.isWritable)
            #expect(throws: WorkspaceStore.Failure.unreadable) { try store.replace([], reviewing: loaded) }
            #expect(try PrivateFile.read(store.fileURL) == original)
        }
    }

    @Test func aNameNeedsVisibleContentButCanIncludeEmojiJoiners() throws {
        defer { removeFixture() }
        for text in ["\u{200d}", " \u{fe0f} ", "\u{2060}\u{feff}", "\u{200b} \u{200b}"] {
            #expect(Workspace.normalizedName(text).isEmpty)
            #expect(throws: WorkspaceStore.Failure.invalid) {
                try store.replace([example(text)], reviewing: .init())
            }
        }
        let emoji = "👩‍💻"
        #expect(Workspace.normalizedName(" \(emoji) ") == emoji)
        let valid = try store.replace([example(emoji), example("开发")], reviewing: .init())
        #expect(store.load() == valid)
    }

    @Test func clampProportionsButNeverTruncateTheTree() throws {
        defer { removeFixture() }
        var record = example()
        var tree = record.tabs[1].layout
        for depth in 1...PaneLayout.maximumDepth {
            tree = .split(
                vertical: true, position: depth.isMultiple(of: 2) ? 1.2 : 0.01,
                first: tree, second: .pane(.init(isFocused: false, start: .localDirectory("/tmp"))))
        }
        record.tabs[1].layout = tree
        let saved = try store.replace([record], reviewing: store.load())
        #expect(store.load() == saved)
        guard case .split(_, let high, .split(_, let low, _, _), _) = saved.records.first?.tabs[1].layout else {
            Issue.record("the tree was truncated")
            return
        }
        #expect(high == 0.95 && low == 0.05)
        record.tabs[1].layout = .split(
            vertical: false, position: 0.5, first: tree,
            second: .pane(.init(isFocused: false, start: .localDirectory("/tmp"))))
        #expect(throws: WorkspaceStore.Failure.invalid) { try store.replace([record], reviewing: saved) }
        #expect(store.load() == saved)
    }

    @Test func mixedAndUnsupportedFilesAreNeverReplaced() throws {
        defer { removeFixture() }
        let good = try JSONEncoder().encode(example())
        let entry = String(decoding: good, as: UTF8.self)
        let unknown = entry.replacingOccurrences(of: "\"remote\"", with: "\"future\"")
        let mixed = #"{"version":1,"workspaces":[\#(entry),\#(unknown),null]}"#
        let newer = #"{"version":42,"workspaces":[]}"#
        for (json, count) in [(mixed, 1), (newer, 0), ("partial", 0)] {
            let original = Data(json.utf8)
            try PrivateFile.write(original, to: store.fileURL)
            let snapshot = store.load()
            #expect(!snapshot.isWritable)
            #expect(snapshot.records.count == count)
            if count == 1 { #expect(snapshot.problems.compactMap(\.index) == [1, 2]) }
            if json == newer { #expect(snapshot.problems.first?.failure == .unsupported) }
            #expect(throws: WorkspaceStore.Failure.unreadable) { try store.replace([], reviewing: snapshot) }
            #expect(try PrivateFile.read(store.fileURL) == original)
        }
    }

    @Test func staleTimeoutLinkAndFailedAtomicWrite() throws {
        defer { removeFixture() }
        let empty = store.load()
        let saved = try store.replace([example()], reviewing: empty)
        let original = try PrivateFile.read(store.fileURL)
        #expect(throws: WorkspaceStore.Failure.stale) { try store.replace([], reviewing: empty) }
        var failing = store
        failing.prepare = { _ in ENOSPC }
        #expect(throws: WorkspaceStore.Failure.writeFailed) { try failing.replace([], reviewing: saved) }
        var timeout = store
        timeout.read = { _, _ in throw POSIXError(.ETIMEDOUT) }
        let snapshot = timeout.load()
        #expect(snapshot.problems.first?.failure == .timeout)
        #expect(throws: WorkspaceStore.Failure.unreadable) { try store.replace([], reviewing: snapshot) }
        #expect(throws: WorkspaceStore.Failure.stale) { try timeout.replace([], reviewing: saved) }
        #expect(try PrivateFile.read(store.fileURL) == original)
        let copy = store.directory.appendingPathComponent("copy")
        try FileManager.default.moveItem(at: store.fileURL, to: copy)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: copy)
        #expect(store.load().problems.first?.failure == .unreadable)
        #expect(throws: WorkspaceStore.Failure.stale) { try store.replace([], reviewing: saved) }
        #expect(try PrivateFile.read(copy) == original)
    }

    @Test func immediateRetryAfterConflictReleasesTheWriterLock() throws {
        defer { removeFixture() }
        let empty = store.load()
        var current = try store.replace([example()], reviewing: empty)
        for index in 1...12 {
            #expect(throws: WorkspaceStore.Failure.stale) { try store.replace([], reviewing: empty) }
            let next = example("Dev \(index)")
            current = try store.replace([next], reviewing: current)
            #expect(store.load()[next.id] == next)
        }
    }

    @Test func readsAndWritesHaveTheSameLimit() throws {
        defer { removeFixture() }
        let saved = try store.replace([example()], reviewing: store.load())
        let large = (0..<32).map { index in
            Workspace(
                name: "Project \(index)", size: .init(width: 500, height: 500),
                tabs: (0..<48).map { _ in
                    let path = "/" + String(repeating: "a", count: 900)
                    return WorkspaceTab(layout: .pane(.init(isFocused: true, start: .localDirectory(path))))
                }, selectedTabIndex: 0)
        }
        #expect(throws: WorkspaceStore.Failure.tooLarge) { try store.replace(large, reviewing: saved) }
        #expect(store.load() == saved)
        try PrivateFile.write(Data(count: WorkspaceStore.maximumBytes + 1), to: store.fileURL)
        #expect(store.load().problems.first?.failure == .tooLarge)
    }

    @Test func headerRejectsBooleanAndNonIntegerVersions() throws {
        defer { removeFixture() }
        for bad in [#"{"version":true,"workspaces":[]}"#, #"{"version":1.5,"workspaces":[]}"#,
                    #"{"version":"1","workspaces":[]}"#] {
            try PrivateFile.write(Data(bad.utf8), to: store.fileURL)
            #expect(store.load().problems.first?.failure == .invalid)
        }
        try PrivateFile.write(Data(#"{"version":99,"workspaces":[]}"#.utf8), to: store.fileURL)
        #expect(store.load().problems.first?.failure == .unsupported)
    }
}
