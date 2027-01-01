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
import Darwin
import Foundation

/// Bind the transfer and any retry to the original virtual device and
/// session-specific output. ADB can recycle a serial after an emulator exits.
nonisolated struct AndroidRecording {
    let sdk: AndroidSDKPaths
    let serial: String
    let avd: String
    let remote: String

    struct FileStamp: Equatable {
        let identity: String
        let bytes: Int
        let modified: Int

        init(_ text: String) throws {
            let fields = text.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 4, let device = UInt64(fields[0]), let inode = UInt64(fields[1]),
                let size = Int(fields[2]), size >= 0, let modified = Int(fields[3]) else {
                throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "Cannot verify the device recording.")
            }
            identity = "\(device):\(inode)"
            bytes = size
            self.modified = modified
        }

        var value: String { "\(identity):\(bytes):\(modified)" }
    }

    private func adb(_ arguments: [String], timeout: Double = 4) async throws -> String {
        let result = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial] + arguments,
            environment: sdk.environment, timeoutSeconds: timeout)
        guard result.status == 0 else {
            throw CortaIPCError(code: "ADB_RECORD_FAILED",
                message: "ADB recording step failed (exit \(result.status)).")
        }
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func verifyDevice() async throws {
        let name = try await adb(["emu", "avd", "name"])
        guard name.split(whereSeparator: \.isNewline).first == Substring(avd) else {
            throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "The original emulator is no longer connected.")
        }
    }

    /// The only shell path is Session's generated UUID, never an AVD name.
    private var regularFile: String { "[ ! -L '\(remote)' ] && [ -f '\(remote)' ]" }
    private var metadata: String { "stat -c '%d:%i:%s:%Y' '\(remote)'" }

    func stamp(waitForOutput: Bool = false) async throws -> FileStamp {
        let wait = """
            for i in $(seq 1 200); do
                [ -s '\(remote)' ] && break
                sleep 0.05
            done
            [ -s '\(remote)' ] || exit 1

            """
        let probe = (waitForOutput ? wait : "") + regularFile + " && " + metadata
        return try await FileStamp(adb(["shell", probe], timeout: waitForOutput ? 12 : 4))
    }

    func stop() async throws {
        try await verifyDevice()
        let stop = """
            for pid in $(pidof screenrecord); do
                if tr '\\000' '\\n' < /proc/$pid/cmdline | grep -Fxq '\(remote)'; then
                    kill -2 "$pid"
                    exit $?
                fi
            done
            exit 1
            """
        _ = try await adb(["shell", stop], timeout: 5)
    }

    func pull(to file: URL, expecting stamp: FileStamp) async throws {
        _ = try await adb(["pull", remote, file.path], timeout: 30)
        let bytes = try SimulatorRecordings.fileSize(file)
        try SimulatorRecordings.validateSize(bytes)
        guard bytes == stamp.bytes, try await self.stamp() == stamp else {
            throw CortaIPCError(code: "ADB_RECORD_FAILED",
                message: "Incomplete recording transfer or the device file changed. Retry to download it again.")
        }
    }

    func removePublishedCopy(_ stamp: FileStamp) async throws {
        try await verifyDevice()
        let remove = "\(regularFile) && [ \"$(\(metadata))\" = '\(stamp.value)' ] && rm -f '\(remote)'"
        _ = try await adb(["shell", remove])
    }
}

extension SimulatorRecordings {
    /// A disconnected ADB client can exit before screenrecord closes the MP4.
    /// Its first transfer can match the device size but still lack a movie index.
    func pullIfNeeded(_ entry: Session, from android: AndroidRecording, interrupted: Bool) async throws {
        if let previous = entry.pulled {
            let local = CaptureAccess.localStamp(entry.local)
            if FileManager.default.fileExists(atPath: entry.local.path) {
                guard let local, local.identity == entry.pulledLocalID else {
                    throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "The local recording was replaced.")
                }
            }
            if local?.bytes == previous.bytes {
                // A playable original can be republished even with the device offline.
                if !interrupted { return }
                if (try? await Self.verifyRecovery(entry.local)) != nil { return }
            }
            try Task.checkCancellation()
            let staleID = local?.bytes == previous.bytes ? local?.identity : nil
            try await refreshDownload(entry, from: android, previous: previous, staleID: staleID)
            return
        }
        let stamp = try await verifiedSource(entry, from: android)
        entry.androidFileID = stamp.identity
        if FileManager.default.fileExists(atPath: entry.local.path) {
            entry.local = entry.local.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        }
        try await android.pull(to: entry.local, expecting: stamp)
        guard let local = CaptureAccess.localStamp(entry.local), local.bytes == stamp.bytes else {
            throw CocoaError(.fileReadUnknown)
        }
        entry.pulledLocalID = local.identity
        entry.pulled = stamp
    }

    private func verifiedSource(_ entry: Session, from android: AndroidRecording) async throws
        -> AndroidRecording.FileStamp {
        try await android.verifyDevice()
        let stamp = try await android.stamp()
        guard entry.androidFileID == nil || entry.androidFileID == stamp.identity else {
            throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "The original device recording was replaced.")
        }
        try Self.validateSize(stamp.bytes)
        return stamp
    }

    @concurrent private nonisolated static func verifyRecovery(_ file: URL) async throws {
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
        try await verifyPlayback(asset)
    }

    private func refreshDownload(
        _ entry: Session, from android: AndroidRecording, previous: AndroidRecording.FileStamp, staleID: String?
    ) async throws {
        let stamp = try await verifiedSource(entry, from: android)
        guard stamp.identity == previous.identity, stamp.bytes >= previous.bytes, stamp.modified >= previous.modified
        else { throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "The original recording changed.") }

        let candidate = entry.local.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { if candidate != entry.local { _ = unlink(candidate.path) } }
        try await android.pull(to: candidate, expecting: stamp)
        guard let downloaded = CaptureAccess.localStamp(candidate), downloaded.bytes == stamp.bytes else {
            throw CocoaError(.fileReadUnknown)
        }
        try await Self.verifyRecovery(candidate)
        try await android.verifyDevice()
        guard try await android.stamp() == stamp else {
            throw CortaIPCError(code: "ADB_RECORD_FAILED", message: "The recording changed during recovery.")
        }
        try Task.checkCancellation()
        guard entry.access?.isRevoked != true else { throw CancellationError() }
        guard let verified = CaptureAccess.localStamp(candidate), verified.identity == downloaded.identity,
            verified.bytes == downloaded.bytes else { throw CocoaError(.fileReadUnknown) }
        // Preserve the recovery path only for the same incomplete file. The
        // user's chosen destination still goes through exclusive publication.
        if let staleID {
            guard let current = CaptureAccess.localStamp(entry.local), current.identity == staleID,
                current.bytes == previous.bytes, rename(candidate.path, entry.local.path) == 0
            else { throw CocoaError(.fileWriteUnknown) }
        } else {
            entry.local = candidate
        }
        entry.pulledLocalID = downloaded.identity
        entry.pulled = stamp
    }
}
