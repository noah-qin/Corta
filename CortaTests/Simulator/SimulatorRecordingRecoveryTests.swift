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
struct SimulatorRecordingRecoveryTests {
    private let recordings = SimulatorRecordings()
    private let owner = "ui:fixture"
    private let device = "android:Fixture"
    private let destination = URL(fileURLWithPath: "/fixture/video.mp4")

    @Test func onlyCurrentFailureCanReleaseItsSlotAndKeepsRecoveryFiles() throws {
        let entry = try recordings.reserve(device, owner: owner, destination: destination)
        let folder = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("recovery".utf8).write(to: entry.local)
        let model = SimulatorSidebarModel()
        model.recordings = recordings
        model.recordingOwner = owner
        let selected = CortaIPCDevice(udid: device, name: "Fixture", runtime: "37", state: "Booted")
        model.device = selected
        model.recordingSessions[device] = UUID()
        let failure = CortaIPCError(code: "RECORD_EXPORT_FAILED", message: entry.local.path)
        entry.state = "saving"
        recordings.complete(entry, id: device, failure: failure)
        let previous = try #require(model.recordingRetryID)
        #expect(!recordings.cancelRetry(device, owner: "ui:other", id: previous))
        entry.state = "saving"
        #expect(!model.cancelRecordingRetry(previous))
        recordings.complete(entry, id: device, failure: failure)
        let current = try #require(model.recordingRetryID)
        #expect(!model.cancelRecordingRetry(previous))
        model.device = nil
        #expect(!model.cancelRecordingRetry(current))
        model.device = selected
        let issue = SimulatorIssue(failure, context: .record)
        model.recordingRecovery[device] = issue
        model.showIssue(issue)
        #expect(model.cancelRecordingRetry(current))
        #expect(model.actionIssue == nil && model.recordingRecovery.isEmpty)
        #expect(model.recordingSessions.isEmpty && model.recordingAction == .start)
        let next = try recordings.reserve(device, owner: owner, destination: destination)
        defer { recordings.abandonStartup(next, id: device) }
        #expect(!model.cancelRecordingRetry(current))
        #expect(try Data(contentsOf: entry.local) == Data("recovery".utf8))
    }
}

extension SimulatorRecordingRecoveryTests {
    @Test func emptyCaptureAndTooLargeAreDifferentFailures() async throws {
        let entry = try recordings.reserve(device, owner: owner, destination: destination)
        defer { try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent()) }
        try Data().write(to: entry.local)
        do {
            try await SimulatorRecordings.validateAndPublish(entry.local, to: destination)
            Issue.record("An empty file was published")
        } catch let error as CortaIPCError {
            #expect(error.code == "RECORD_EMPTY")
        }
        try SimulatorRecordings.validateSize(1_073_741_824)
        #expect(throws: CocoaError.self) { try SimulatorRecordings.validateSize(1_073_741_825) }
    }

    // A private executable emulates ADB. No SDK lookup, emulator or daemon.
    private func prepareTransfer() throws -> SimulatorRecordings.Session {
        let entry = try recordings.reserve(device, owner: owner, destination: destination)
        let root = entry.local.deletingLastPathComponent()
        let executable = root.appendingPathComponent("fixture")
        let script = """
            #!/bin/sh
            set -eu
            cd "$ANDROID_HOME"
            [ "$1" = -s ] && [ "$2" = emulator-0000 ] || exit 55
            case "$3" in
                emu) /bin/cat avd ;;
                shell)
                    case "$4" in
                        *"rm -f"*) echo cleanup >> log ;;
                        *"stat -c"*"\(entry.remote)"*) /bin/cat stamp ;;
                        *) exit 56 ;;
                    esac ;;
                pull)
                    [ "$4" = "\(entry.remote)" ] || exit 57
                    echo pull >> log
                    /bin/cp movie "$5"
                    if [ -f swap ]; then echo Other >avd; fi
                    if [ -f hold ]; then echo pending >>log; exec /bin/sleep 10; fi
                    ;;
                *) exit 58 ;;
            esac
            """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let sdk = AndroidSDKPaths(sdkRoot: root, adbPath: executable.path,
            emulatorPath: "", aapt2Path: nil, avdRootDirectory: root)
        entry.android = AndroidRecording(sdk: sdk, serial: "emulator-0000", avd: "Fixture", remote: entry.remote)
        entry.androidFileID = "1:2"
        entry.process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try entry.process.run()
        entry.process.waitUntilExit()
        entry.state = "recording"
        return entry
    }

    @Test func retryRejectsReusedSerialAndChangedFileBeforeDownloading() async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("log")
        for (name, stamp) in [("Other", "1:2:8:5"), ("Fixture", "1:3:8:5"), ("Fixture", "1:2:0:5")] {
            try Data(name.utf8).write(to: root.appendingPathComponent("avd"))
            try Data(stamp.utf8).write(to: root.appendingPathComponent("stamp"))
            let retry = entry.state == "failed"
            await #expect(throws: CortaIPCError.self) {
                try await recordings.finish(device, owner: owner, retry: retry)
            }
            #expect(entry.state == "failed" && entry.pulled == nil)
            #expect(!FileManager.default.fileExists(atPath: log.path))
        }
        #expect(entry.failure?.message.contains("0 bytes") == true)
        #expect(entry.failure?.message.contains(entry.remote) == true)
    }

    @Test func successWithEmptyPullAndShortReadBothRetryIntoFreshFiles() async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Fixture".utf8).write(to: root.appendingPathComponent("avd"))
        try Data("1:2:8:5".utf8).write(to: root.appendingPathComponent("stamp"))
        let first = entry.local
        try Data().write(to: root.appendingPathComponent("movie"))
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner) }
        #expect(entry.pulled == nil && entry.failure?.message.contains("0 bytes") == true)
        try Data("partial".utf8).write(to: root.appendingPathComponent("movie"))
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        let second = entry.local
        #expect(entry.pulled == nil && entry.failure?.message.contains("Incomplete") == true)
        #expect(first != second)
        #expect(try Data(contentsOf: first).isEmpty)
        #expect(try Data(contentsOf: second) == Data("partial".utf8))
        let id = try #require(recordings.retryID(device, owner: owner))
        #expect(recordings.cancelRetry(device, owner: owner, id: id))
        #expect(try Data(contentsOf: second) == Data("partial".utf8))
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\npull\n")
    }
}

extension SimulatorRecordingRecoveryTests {
    @Test func retryPullsOnceThenRepublishesOfflineWithoutLosingRecoveryFiles() async throws {
        let entry = try prepareTransfer()
        let first = entry.local
        let root = first.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appendingPathComponent("movie")
        let avd = root.appendingPathComponent("avd")
        let conflict = root.appendingPathComponent("exists.mp4")
        entry.destination = conflict
        try Data("existing".utf8).write(to: conflict)
        try Data("Fixture".utf8).write(to: avd)
        try await SimulatorRecordingFixture.write(movie, count: 1)
        let video = try Data(contentsOf: movie)
        try Data("1:2:\(video.count):5".utf8).write(to: root.appendingPathComponent("stamp"))
        try Data().write(to: movie)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner) }
        try video.write(to: movie)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        #expect(entry.pulled?.bytes == video.count)
        #expect(try Data(contentsOf: entry.local) == video)
        try Data("Other".utf8).write(to: avd)
        let saved = root.appendingPathComponent("new.mp4")
        _ = try await recordings.finish(device, owner: owner, retry: true, out: saved.path)
        #expect(try Data(contentsOf: saved) == video)
        #expect(try Data(contentsOf: conflict) == Data("existing".utf8))
        #expect(try Data(contentsOf: first).isEmpty)
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\npull\n")
        #expect(!recordings.isBusy(device))
    }
}

extension SimulatorRecordingRecoveryTests {
    @Test(arguments: [true, false])
    func cancelledAndroidStartupRemovesOnlyTheMatchingDeviceCopy(matching: Bool) async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("Fixture".utf8).write(to: root.appendingPathComponent("avd"))
        let stamp = matching ? "1:2:4096:5" : "1:3:4096:5"
        try Data(stamp.utf8).write(to: root.appendingPathComponent("stamp"))
        let access = SimulatorRecordings.CaptureAccess(until: .now.advanced(by: .seconds(30)))
        entry.access = access
        access.revoke(at: .now)
        access.observe(identity: "1:2", bytes: 4096)
        #expect(access.confirmedBytes == 0)
        let finalize = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await recordings.finish(device, owner: owner)
        }
        await #expect(throws: CortaIPCError.self) { try await finalize.value }
        #expect(recordings.discardedCapture(device, owner: owner)?.code == "RECORD_CAPTURE_REVOKED")
        #expect(!recordings.isBusy(device) && recordings.retryID(device, owner: owner) == nil)
        let log = root.appendingPathComponent("log")
        if matching {
            #expect(try String(contentsOf: log, encoding: .utf8) == "cleanup\n")
        } else {
            #expect(!FileManager.default.fileExists(atPath: log.path))
        }
    }

    @Test func revokedAndroidRetryOnlyUsesTheFilteredLocalCopy() async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = root.appendingPathComponent("source.mp4")
        let existing = root.appendingPathComponent("exists.mp4")
        entry.destination = existing
        try Data("existing".utf8).write(to: existing)
        try Data("Fixture".utf8).write(to: root.appendingPathComponent("avd"))
        try await SimulatorRecordingFixture.write(movie, count: 10)
        let tracks = try await AVURLAsset(url: movie).loadTracks(withMediaType: .video)
        let cursor = try #require(tracks.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        let first = cursor.currentSampleStorageRange
        let video = try Data(contentsOf: movie)
        try video.write(to: root.appendingPathComponent("movie"))
        try Data("1:2:\(video.count):5".utf8).write(to: root.appendingPathComponent("stamp"))
        let access = SimulatorRecordings.CaptureAccess(until: .now.advanced(by: .seconds(30)))
        access.observe(identity: "1:2", bytes: Int(first.offset + first.length))
        entry.access = access
        access.revoke(at: .now)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner) }
        #expect(access.protected && access.removedRemote)
        #expect(entry.failure?.message.contains(entry.remote) == false)
        let recovery = try Data(contentsOf: entry.local)
        let file = root.appendingPathComponent("retry.mp4")
        try Data("Replaced".utf8).write(to: root.appendingPathComponent("avd"))
        _ = try await recordings.finish(device, owner: owner, retry: true, out: file.path)
        let saved = try await AVURLAsset(url: file).loadTracks(withMediaType: .video)
        let result = try #require(saved.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        #expect(result.stepInDecodeOrder(byCount: 1) == 0)
        #expect(try Data(contentsOf: file) == recovery)
        #expect(try Data(contentsOf: existing) == Data("existing".utf8))
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\ncleanup\n")
    }
}

extension SimulatorRecordingRecoveryTests {
    /// Simulate a successful ADB transfer before screenrecord finishes the
    /// container. The device later closes the same inode with a readable movie.
    private func interrupt(_ entry: SimulatorRecordings.Session) async throws -> Data {
        let root = entry.local.deletingLastPathComponent()
        entry.destination = root.appendingPathComponent("saved.mp4")
        try Data("Fixture".utf8).write(to: root.appendingPathComponent("avd"))
        let movie = root.appendingPathComponent("movie")
        let stamp = root.appendingPathComponent("stamp")
        let source = root.appendingPathComponent("complete.mp4")
        try await SimulatorRecordingFixture.write(source, count: 4)
        let complete = try Data(contentsOf: source)
        let partial = complete.prefix(32)
        try partial.write(to: movie)
        try Data("1:2:32:5".utf8).write(to: stamp)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner) }
        try #require(entry.pulled?.bytes == partial.count && entry.state == "failed")
        #expect(try Data(contentsOf: entry.local) == partial)
        try complete.write(to: movie)
        try Data("1:2:\(complete.count):6".utf8).write(to: stamp)
        return complete
    }

    @Test func interruptedRetryReplacesInvalidCacheThenRepublishesOffline() async throws {
        let entry = try prepareTransfer()
        let original = entry.local
        let root = original.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let complete = try await interrupt(entry)
        let conflict = entry.destination
        try Data("existing".utf8).write(to: conflict)
        await #expect(throws: CortaIPCError.self) {
            try await recordings.finish(device, owner: "other", retry: true)
        }
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\n")
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        #expect(entry.local == original && entry.pulled?.bytes == complete.count)
        #expect(try Data(contentsOf: original) == complete)
        #expect(try Data(contentsOf: conflict) == Data("existing".utf8))
        try Data("Other".utf8).write(to: root.appendingPathComponent("avd"))
        let saved = root.appendingPathComponent("alternate.mp4")
        _ = try await recordings.finish(device, owner: owner, retry: true, out: saved.path)
        #expect(try Data(contentsOf: saved) == complete)
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\npull\n")
        #expect(!recordings.isBusy(device))
    }

    @Test func interruptedRetryKeepsCacheOnFailedTransferOrReboundDevice() async throws {
        let entry = try prepareTransfer()
        let original = entry.local
        let root = original.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let complete = try await interrupt(entry)
        let movie = root.appendingPathComponent("movie")
        let stamp = root.appendingPathComponent("stamp")
        for step in ["inode", "short", "corrupt", "rebound"] {
            let identity = step == "inode" ? "1:3" : "1:2"
            try Data("\(identity):\(complete.count):6".utf8).write(to: stamp)
            if step == "short" { try complete.prefix(90).write(to: movie) }
            if step == "corrupt" { try Data(count: complete.count).write(to: movie) }
            if step == "rebound" {
                try complete.write(to: movie)
                try Data().write(to: root.appendingPathComponent("swap"))
            }
            await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
            #expect(entry.local == original && entry.pulled?.value == "1:2:32:5")
            #expect(try Data(contentsOf: original) == complete.prefix(32))
            #expect(!FileManager.default.fileExists(atPath: entry.destination.path))
            #expect(entry.failure?.message.contains(original.path) == true)
            let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(files.filter { $0.hasSuffix(".mp4") }.sorted() == ["capture.mp4", "complete.mp4"])
        }
        let log = try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8)
        #expect(log == "pull\npull\npull\npull\n")
    }

    @Test func retryNeverReplacesAnUnrelatedLocalFileOfIdenticalLength() async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await interrupt(entry)
        let unrelated = Data(repeating: 42, count: 32)
        try unrelated.write(to: entry.local, options: .atomic)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        #expect(try Data(contentsOf: entry.local) == unrelated)
        #expect(!FileManager.default.fileExists(atPath: entry.destination.path))
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\n")
    }

    @Test func expiredAndroidRetryDoesNotReadTheDeviceOrPublish() async throws {
        let entry = try prepareTransfer()
        let root = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let complete = try await interrupt(entry)
        let access = SimulatorRecordings.CaptureAccess(until: .now + .milliseconds(30))
        entry.access = access
        access.seal()
        try await Task.sleep(until: access.until, clock: .continuous)
        await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        #expect(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8) == "pull\n")
        #expect(try Data(contentsOf: entry.local) == complete.prefix(32))
        await #expect(throws: CancellationError.self) {
            try await SimulatorRecordings.validateAndPublish(
                root.appendingPathComponent("complete.mp4"), to: entry.destination, retryUntil: access.until)
        }
        #expect(!FileManager.default.fileExists(atPath: entry.destination.path))
    }

    @Test(arguments: [true, false])
    func cancelledOrRevokedRepullDiscardsOnlyTheCandidate(revoke: Bool) async throws {
        let entry = try prepareTransfer()
        let original = entry.local
        let root = original.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        entry.access = SimulatorRecordings.CaptureAccess(until: .now + .seconds(30))
        let complete = try await interrupt(entry)
        let log = root.appendingPathComponent("log")
        try Data().write(to: root.appendingPathComponent("hold"))
        let task = Task { try await recordings.finish(device, owner: owner, retry: true) }
        for _ in 0..<300 {
            if try String(contentsOf: log, encoding: .utf8).contains("pending") { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        if revoke { recordings.withdrawCapture(pane: owner) } else { task.cancel() }
        await #expect(throws: CortaIPCError.self) { try await task.value }
        if revoke {
            await #expect(throws: CortaIPCError.self) { try await recordings.finish(device, owner: owner, retry: true) }
        }
        #expect(try String(contentsOf: log, encoding: .utf8) == "pull\npull\npending\n")
        #expect(try Data(contentsOf: original) == complete.prefix(32))
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(files.filter { $0.hasSuffix(".mp4") }.sorted() == ["capture.mp4", "complete.mp4"])
        #expect(!FileManager.default.fileExists(atPath: entry.destination.path))
    }
}
