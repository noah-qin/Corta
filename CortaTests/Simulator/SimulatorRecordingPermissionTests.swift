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

import AVFoundation
import CortaIPC
import Foundation
import Testing

@testable import Corta

@MainActor
struct SimulatorRecordingPermissionTests {
    typealias Access = SimulatorRecordings.CaptureAccess

    @Test func expiryAndRevocationOnlyMoveTheBoundaryEarlier() {
        let start = ContinuousClock.now
        let cutoff = start.advanced(by: .seconds(5))
        let access = Access(until: cutoff)
        access.observe(identity: "original", bytes: 120, at: start)
        access.observe(identity: "original", bytes: 500, at: cutoff)
        access.revoke(at: cutoff.advanced(by: .seconds(2)))
        access.seal(at: cutoff.advanced(by: .seconds(1)))
        #expect(access.needsProtection)
        #expect(access.confirmedBytes == 120)
        access.revoke(at: start)
        #expect(access.confirmedBytes == 0)
        access.revoke(at: cutoff)
        #expect(access.confirmedBytes == 0)
        let completed = Access(until: cutoff)
        completed.seal(at: start)
        completed.revoke(at: cutoff)
        #expect(!completed.needsProtection)
    }

    @Test func cannotReuseAChangedOrShortenedSource() {
        for (name, size) in [("changed", 500), ("original", 99)] {
            let access = Access(until: .now.advanced(by: .seconds(30)))
            access.observe(identity: "original", bytes: 100)
            access.observe(identity: name, bytes: size)
            #expect(access.needsProtection)
            #expect(access.confirmedBytes == 0)
        }
    }

    @Test func removingUnrelatedPermissionsDoesNotInterruptCaptureOrOtherOwners() throws {
        let recordings = SimulatorRecordings.shared
        let auth = SimulatorAuthorization()
        var config = Configuration()
        config.simulatorCLI = true
        config.simulatorCLICapture = true
        config.simulatorCLIInput = true
        auth.grant([.input, .capture], configuration: config)
        let id = UUID().uuidString
        let other = UUID().uuidString
        let editor = UUID().uuidString
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let entry = try recordings.reserve(id, owner: auth.paneID.uuidString, destination: destination)
        defer { recordings.abandonStartup(entry, id: id) }
        let second = try recordings.reserve(other, owner: "other", destination: destination)
        defer { recordings.abandonStartup(second, id: other) }
        let manual = try recordings.reserve(editor, owner: "ui:other", destination: destination)
        defer { recordings.abandonStartup(manual, id: editor) }
        let deadline = try #require(auth.deadline)
        entry.access = Access(until: deadline)
        second.access = Access(until: deadline)
        auth.grant([.capture], configuration: config)
        #expect(!entry.stopRequested && entry.access?.isRevoked == false)
        config.simulatorCLICapture = false
        auth.restrict(to: config)
        #expect(entry.stopRequested && entry.access?.isRevoked == true)
        config.simulatorCLICapture = true
        auth.grant([.capture], configuration: config)
        #expect(entry.access?.isRevoked == true)
        #expect(!second.stopRequested && second.access?.isRevoked == false)
        #expect(!manual.stopRequested && manual.access == nil)
        auth.reset()
    }

    @Test func partialSampleAndContainerHeaderAreNeverPublished() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = root.appendingPathComponent("raw.mp4")
        try await SimulatorRecordingFixture.write(raw, count: 8)
        let track = try await AVURLAsset(url: raw).loadTracks(withMediaType: .video)
        let cursor = try #require(track.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        let range = cursor.currentSampleStorageRange
        let size = Int(range.offset + range.length)
        for bound in [0, Int(range.offset), size - 1] {
            let out = root.appendingPathComponent(UUID().uuidString + ".mp4")
            await #expect(throws: (any Error).self) {
                try await SimulatorRecordings.copyAuthorizedSamples(raw, through: bound, to: out)
            }
        }
        let allowed = root.appendingPathComponent("prefix.mp4")
        try await SimulatorRecordings.copyAuthorizedSamples(raw, through: size, to: allowed)
        let result = try await AVURLAsset(url: allowed).loadTracks(withMediaType: .video)
        let prefix = try #require(result.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        #expect(prefix.stepInDecodeOrder(byCount: 1) == 0)
    }

    @Test(arguments: [true, false])
    func revokedLocalRecordingCannotRecoverUnconfirmedFrames(confirmed: Bool) async throws {
        let recordings = SimulatorRecordings()
        let owner = "pane"
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = root.appendingPathComponent("existing.mp4")
        let sentinel = Data("already here".utf8)
        try sentinel.write(to: existing)
        let entry = try recordings.reserve(id, owner: owner, destination: existing)
        let source = entry.local
        defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
        try await SimulatorRecordingFixture.write(source, count: 10)
        let access = Access(until: .now.advanced(by: .seconds(30)))
        entry.access = access
        let stamp = try #require(Access.localStamp(source))
        let tracks = try await AVURLAsset(url: source).loadTracks(withMediaType: .video)
        let range = try #require(tracks.first?.makeSampleCursorAtFirstSampleInDecodeOrder()?.currentSampleStorageRange)
        let bytes = range.offset + (confirmed ? range.length : 0)
        access.observe(identity: stamp.identity, bytes: Int(bytes))
        entry.process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try entry.process.run()
        entry.process.waitUntilExit()
        entry.state = "saving"
        recordings.withdrawCapture(pane: owner)
        #expect(access.needsProtection)
        entry.state = "recording"
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(id, owner: owner) }
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try Data(contentsOf: existing) == sentinel)
        if !confirmed {
            #expect(recordings.discardedCapture(id, owner: owner)?.code == "RECORD_CAPTURE_REVOKED")
            #expect(recordings.discardedCapture(id, owner: "other") == nil)
            #expect(!recordings.isBusy(id))
            #expect(recordings.retryID(id, owner: owner) == nil)
            return
        }
        let recovery = try Data(contentsOf: entry.local)
        let movie = try await AVURLAsset(url: entry.local).loadTracks(withMediaType: .video)
        let cursor = try #require(movie.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        #expect(cursor.stepInDecodeOrder(byCount: 1) == 0)
        let retry = root.appendingPathComponent("new.mp4")
        _ = try await recordings.finish(id, owner: owner, retry: true, out: retry.path)
        #expect(try Data(contentsOf: retry) == recovery)
        #expect(!recordings.isBusy(id))
    }
}

extension SimulatorRecordingPermissionTests {
    enum LateFile: CaseIterable { case recorder, readOnly, replaced }

    @Test(arguments: LateFile.allCases)
    func revokedStartupRequiresTheLiveOriginalWriter(_ file: LateFile) async throws {
        let recordings = SimulatorRecordings()
        let id = UUID().uuidString
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".mp4")
        let entry = try recordings.reserve(id, owner: id, destination: output)
        let folder = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let access = Access(until: .now.advanced(by: .seconds(30)))
        entry.access = access
        recordings.withdrawCapture(pane: id)
        let held = Pipe()
        let process = entry.process
        let ready = folder.appendingPathComponent("ready")
        let open = file == .readOnly ? "exec 3<\"$1\"" : "exec 3>\"$1\"; printf frame >&3"
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-ec", "read go; \(open); touch \"$2\"; read done", "record", entry.local.path, ready.path]
        process.standardInput = held
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let watcher = try #require(access.watchLocalWriter(entry))
        defer { watcher.cancel() }
        let other = Data("independent".utf8)
        if file == .readOnly { try other.write(to: entry.local) }
        try held.fileHandleForWriting.write(contentsOf: Data("start\n".utf8))
        for _ in 0..<200 {
            if FileManager.default.fileExists(atPath: ready.path), file == .readOnly || access.identity != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: ready.path))
        access.observeLocal(entry.local)
        #expect(access.confirmedBytes == 0)
        #expect((access.identity == nil) == (file == .readOnly))
        if file == .replaced { try other.write(to: entry.local, options: .atomic) }
        try held.fileHandleForWriting.write(contentsOf: Data("end\n".utf8))
        for _ in 0..<200 where process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!process.isRunning && process.terminationStatus == 0)
        entry.state = "recording"
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(id, owner: id) }
        #expect(recordings.discardedCapture(id, owner: id)?.code == "RECORD_CAPTURE_REVOKED")
        #expect(!FileManager.default.fileExists(atPath: output.path) && recordings.retryID(id, owner: id) == nil)
        if file == .recorder {
            #expect(!FileManager.default.fileExists(atPath: entry.local.path))
        } else {
            #expect(try Data(contentsOf: entry.local) == other)
        }
    }
}
