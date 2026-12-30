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

    /// Preserve the compressed samples and their presentation timestamps.
    /// Only the last sample has no following timestamp to define its end.
    /// Use a cursor because AVAssetReader skips zero-duration tracks.
    static func finalize(_ asset: AVURLAsset, elapsed: Duration, to output: URL) async throws -> Bool {
        let duration = try await asset.load(.duration)
        let seconds = TimeInterval(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard duration.isNumeric, seconds > duration.seconds else { return false }
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
            let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(),
            let format = try await track.load(.formatDescriptions).first,
            cursor.presentationTimeStamp == .zero else { throw CocoaError(.fileReadCorruptFile) }

        let scale = try await track.load(.naturalTimeScale)
        let end = CMTime(seconds: seconds, preferredTimescale: scale)
        let generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.movieTimeScale = scale
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.mediaTimeScale = scale
        input.transform = try await track.load(.preferredTransform)
        let receiver = writer.inputReceiver(for: input)
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        while true {
            let request = AVSampleBufferRequest(start: cursor)
            let sample = try generator.makeSampleBuffer(for: request)
            guard sample.totalSampleSize > 0, sample.presentationTimeStamp < end else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let last = cursor.stepInDecodeOrder(byCount: 1) == 0
            if last {
                let timing = CMSampleTimingInfo(duration: end - sample.presentationTimeStamp,
                    presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: sample.decodeTimeStamp)
                let final = try CMSampleBuffer(copying: sample, withNewTiming: [timing])
                try await receiver.append(CMReadySampleBuffer(unsafeBuffer: final))
                break
            }
            try await receiver.append(CMReadySampleBuffer(unsafeBuffer: sample))
        }
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return true
    }
}
