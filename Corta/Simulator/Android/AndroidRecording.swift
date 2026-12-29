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
import Foundation

/// Android screenrecord is variable-rate. A still display may produce one
/// sample with zero duration, or a short burst followed by no more samples.
nonisolated enum AndroidRecording {
    /// Wait for the muxer to write to this session's file. A live adb client
    /// alone says nothing about whether the guest encoder has started.
    static func waitForOutput(sdk: AndroidSDKPaths, serial: String, remote: String) async throws {
        let probe = """
            for i in $(seq 1 200); do
                [ -s '\(remote)' ] && exit 0
                sleep 0.05
            done
            exit 1
            """
        let result = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "shell", probe],
            environment: sdk.environment, timeoutSeconds: 12)
        guard result.status == 0 else { throw CocoaError(.fileReadUnknown) }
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
