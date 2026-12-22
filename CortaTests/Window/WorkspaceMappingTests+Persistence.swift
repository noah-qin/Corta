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
import CortaTerminal
import Darwin
import Foundation
import Testing

@testable import Corta

extension WorkspaceMappingTests {
    private struct Version: Decodable { let version: Int }

    private func fileVersion() throws -> Int {
        try JSONDecoder().decode(Version.self, from: PrivateFile.read(store.fileURL)).version
    }

    @Test func writesTheMinimumCompatibleManualVersion() throws {
        try prepare()
        defer { cleanup() }
        let record = layout()
        let basic = try store.replace([record], reviewing: store.load())
        #expect(try fileVersion() == 1)
        var mapping = try Mapping.inspect(record, from: source, to: target)
        mapping.rows[0].choice = .pending
        let next = try mapping.result(temporary: false, newName: "New")
        #expect(next.panes.map(\.start) == [
            .chooseDirectory, .manualRemote(fallbackDirectory: nil), .manualPreset(fallbackDirectory: nil),
            .mapped(.local, target + "/docs"),
        ])
        let both = try store.replace([record, next], reviewing: basic)
        #expect(try fileVersion() == 2)
        #expect(store.load() == both)
        let bytes = try PrivateFile.read(store.fileURL)
        let file = String(decoding: bytes, as: UTF8.self)
        #expect(!file.contains("sourceRoot") && !file.contains("targetRoot") && !file.contains("command"))
        #expect(file.contains(#""kind":"chooseDirectory""#) && file.contains(#""mapped":true"#))
        let permissions = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect(permissions[.posixPermissions] as? Int == 0o600)
        let back = try store.replace([record], reviewing: both)
        #expect(try fileVersion() == 1)
        #expect(back == basic)
    }

    @Test func unknownOrDisguisedNewerIntentMakesTheLibraryReadOnly() throws {
        try prepare()
        defer { cleanup() }
        let record = layout()
        let mapping = try Mapping.inspect(record, from: source, to: target)
        let mapped = try mapping.result(temporary: false)
        _ = try store.replace([mapped], reviewing: store.load())
        let data = try PrivateFile.read(store.fileURL)
        let text = String(decoding: data, as: UTF8.self)
        for version in [1, 3] {
            let replaced = text.replacingOccurrences(of: #""version":2"#, with: #""version":\#(version)"#)
            let malformed = Data(replaced.utf8)
            try PrivateFile.write(malformed, to: store.fileURL)
            let snapshot = store.load()
            #expect(!snapshot.isWritable && snapshot.records.isEmpty)
            #expect(snapshot.problems.first?.failure == (version == 1 ? .invalid : .unsupported))
            #expect(throws: WorkspaceStore.Failure.unreadable) { try store.replace([], reviewing: snapshot) }
            #expect(try PrivateFile.read(store.fileURL) == malformed)
        }
        for entry in [
            #"{"kind":"chooseDirectory","directory":"/home"}"#,
            #"{"kind":"chooseDirectory","mapped":true,"directory":"/somewhere"}"#,
            #"{"kind":"remote","mapped":true}"#,
            #"{"kind":"local","mapped":true,"directory":".."}"#,
        ] {
            #expect(throws: WorkspaceStore.Failure.invalid) {
                try JSONDecoder().decode(WorkspacePaneStart.self, from: Data(entry.utf8))
            }
        }
    }

    @Test func pendingAndMappedStartsRemainNonExecutableOnAutomaticRestore() throws {
        try prepare()
        defer { cleanup() }
        var view = try Mapping.inspect(layout(), from: source, to: target)
        view.rows[1].choice = .pending
        let saved = try view.result(temporary: true)
        let frame = CGRect(x: 80, y: 60, width: 960, height: 640)
        let manual = saved.manualStates(frame: frame)
        let detached = try #require(WorkspaceRestore.resolve([manual], in: .init(), live: []).first)
        #expect(detached.workspaceID == nil)
        #expect(detached.states.allSatisfy {
            $0.workspaceID == nil && $0.workspaceTabID == nil && $0.layout.workspacePaneIDs.isEmpty
        })
        #expect(detached.states[0].layout.firstWorkspaceSlot?.startsLocalShell == true)
        #expect(detached.states[1].layout.firstWorkspaceSlot?.startsLocalShell == false)
        let windows = SessionRestore(directory: store.directory)
        let plain = WindowState(frame: .init(frame), layout: .pane(directory: other))
        var states = [plain] + detached.states
        for _ in 0..<2 {
            windows.save(states)
            let data = try PrivateFile.read(windows.fileURL)
            let headers = try JSONDecoder().decode([Version].self, from: data)
            #expect(headers.map(\.version) == [3, 4, 4])
            #expect(headers.filter { $0.version <= 3 }.count == 1)
            #expect(!windows.holdsNewerState())
            states = windows.loadUnchecked()
            try #require(states.count == 3)
            let mapped = states[1].layout.firstWorkspaceSlot
            let pending = states[2].layout.firstWorkspaceSlot
            #expect(mapped?.pending == .mapped(.local, target) && mapped?.startsLocalShell == false)
            #expect(pending?.pending == .chooseDirectory && pending?.startsLocalShell == false)
        }
        let text = String(decoding: try PrivateFile.read(windows.fileURL), as: UTF8.self)
        let disguised = Data(text.replacingOccurrences(of: #""version":4"#, with: #""version":3"#).utf8)
        try PrivateFile.write(disguised, to: windows.fileURL)
        #expect(windows.loadUnchecked().count == 1)
        #expect(windows.holdsNewerState())
        windows.save([])
        #expect(try PrivateFile.read(windows.fileURL) == disguised)
    }

    @Test func changedLinkAtSpawnCannotRedirectToAnotherDirectory() throws {
        try prepare()
        defer { cleanup() }
        let original = target + "/docs"
        let moved = target + "/moved"
        var calls = 0
        #expect(throws: PTYError.self) {
            try PaneSpawn.start(
                size: .init(rows: 20, columns: 72), directory: original, scrollbackLimit: 40,
                configuredShell: "/bin/sh", strictDirectory: true,
                beforeSpawn: { _ throws(PTYError) in
                    calls += 1
                    guard rename(original, moved) == 0 && symlink(other, original) == 0 else {
                        throw .spawnFailed(code: errno)
                    }
                }, requireResolvedDirectory: true)
        }
        #expect(calls == 1)
        #expect(throws: PTYError.spawnFailed(code: EINVAL)) {
            try PaneSpawn.start(
                size: .init(rows: 20, columns: 72), directory: original, scrollbackLimit: 40,
                requireResolvedDirectory: true)
        }
    }
}
