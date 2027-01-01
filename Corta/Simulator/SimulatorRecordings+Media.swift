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

extension SimulatorRecordings {
    nonisolated static func fileSize(_ file: URL) throws -> Int {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }
        return Int(info.st_size)
    }

    nonisolated static func validateSize(_ bytes: Int) throws {
        guard bytes > 0 else {
            throw CortaIPCError(code: "RECORD_EMPTY", message: "The recording file is empty (0 bytes).")
        }
        guard bytes <= 1_073_741_824 else { throw CocoaError(.fileReadTooLarge) }
    }

    @concurrent nonisolated static func validateAndPublish(
        _ url: URL, to destination: URL, androidElapsed: Duration? = nil, preserveMovieDuration: Bool = false,
        retryUntil: ContinuousClock.Instant? = nil
    ) async throws {
        try validateSize(fileSize(url))
        let asset = AVURLAsset(url: url)
        guard try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
        if androidElapsed != nil || preserveMovieDuration {
            let output = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
            defer { _ = unlink(output.path) }
            if try await finalize(asset, androidElapsed: androidElapsed, to: output) {
                try await validateAndPublish(output, to: destination, retryUntil: retryUntil)
                return
            }
        }
        try await verifyPlayback(asset)
        try Task.checkCancellation()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try Task.checkCancellation()
        if let retryUntil, retryUntil <= .now { throw CancellationError() }
        try SimulatorTempStorage.publish(data, to: destination)
    }

    /// Movie metadata alone cannot prove that a decoder can read the video.
    /// Bound the probe to two small frames, even for a full-length recording.
    nonisolated static func verifyPlayback(_ asset: AVURLAsset) async throws {
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero,
            let track = try await asset.loadTracks(withMediaType: .video).first,
            let first = track.makeSampleCursorAtFirstSampleInDecodeOrder() else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        _ = try await generator.image(at: .zero)
        if first.stepInDecodeOrder(byCount: 1) == 1 {
            let tick = CMTime(value: 1, timescale: try await track.load(.naturalTimeScale))
            _ = try await generator.image(at: max(.zero, duration - tick))
        }
    }

    /// simctl may set the edit duration to the actual stop time while the
    /// sample table covers just 1/15 second. Other players then stop early.
    /// Android instead supplies time measured from muxer readiness to stop.
    private nonisolated static func finalize(
        _ asset: AVURLAsset, androidElapsed: Duration?, to output: URL
    ) async throws -> Bool {
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, let track = try await asset.loadTracks(withMediaType: .video).first,
            let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(),
            let last = track.makeSampleCursorAtLastSampleInDecodeOrder(),
            let format = try await track.load(.formatDescriptions).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let scale = try await track.load(.naturalTimeScale)
        let end: CMTime
        if let elapsed = androidElapsed {
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            end = CMTime(seconds: seconds, preferredTimescale: scale)
            guard end > duration else { return false }
        } else {
            end = duration.convertScale(scale, method: .default)
            let sampleEnd = last.decodeTimeStamp + last.currentSampleDuration
            guard sampleEnd.isNumeric, end > sampleEnd else { return false }
        }
        let start = cursor.presentationTimeStamp
        guard start.isNumeric, cursor.decodeTimeStamp == .zero, end > last.decodeTimeStamp else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // With reordered frames the last sample in decode order can be
        // displayed before the last picture. Its duration closes the DTS
        // timeline. Preserve the composition offsets and movie edit.
        let tail = end - last.decodeTimeStamp
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.movieTimeScale = scale
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.mediaTimeScale = scale
        input.transform = try await track.load(.preferredTransform)
        let receiver = writer.inputReceiver(for: input)
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: start)
        try await appendSamples(asset, cursor: cursor, to: receiver, end: start + end, tail: tail)
        writer.endSession(atSourceTime: start + end)
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return true
    }

    private nonisolated static func appendSamples(
        _ asset: AVURLAsset, cursor: AVSampleCursor, to receiver: AVAssetWriterInput.SampleBufferReceiver,
        end: CMTime, tail: CMTime
    ) async throws {
        let generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
        while true {
            let request = AVSampleBufferRequest(start: cursor)
            let sample = try generator.makeSampleBuffer(for: request)
            guard sample.totalSampleSize > 0, sample.presentationTimeStamp < end else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let last = cursor.stepInDecodeOrder(byCount: 1) == 0
            if last {
                let timing = CMSampleTimingInfo(duration: tail,
                    presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: sample.decodeTimeStamp)
                let final = try CMSampleBuffer(copying: sample, withNewTiming: [timing])
                try await receiver.append(CMReadySampleBuffer(unsafeBuffer: final))
                break
            }
            try await receiver.append(CMReadySampleBuffer(unsafeBuffer: sample))
        }
    }
}

extension SimulatorRecordings {
    /// An edit list can hide later frames without removing their bytes. Copy
    /// only complete, contiguous-in-decode-order samples from the verified file.
    @concurrent nonisolated static func copyAuthorizedSamples(
        _ source: URL, through limit: Int, to output: URL
    ) async throws {
        try validateSize(fileSize(source))
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
            let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(),
            cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue,
            let format = try await track.load(.formatDescriptions).first,
            cursor.presentationTimeStamp.isNumeric, cursor.decodeTimeStamp == .zero else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let scale = try await track.load(.naturalTimeScale)
        writer.movieTimeScale = scale
        input.mediaTimeScale = scale
        input.transform = try await track.load(.preferredTransform)
        let receiver = writer.inputReceiver(for: input)
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: cursor.presentationTimeStamp)
        let end = try await appendAuthorized(asset, cursor: cursor, to: receiver, limit: Int64(limit))
        writer.endSession(atSourceTime: end)
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        try await verifyPlayback(AVURLAsset(url: output))
    }

    private nonisolated static func appendAuthorized(
        _ asset: AVURLAsset, cursor: AVSampleCursor, to receiver: AVAssetWriterInput.SampleBufferReceiver,
        limit: Int64
    ) async throws -> CMTime {
        let generator = AVSampleBufferGenerator(asset: asset, timebase: nil)
        var previousEnd: Int64 = 0
        var end: CMTime?
        repeat {
            let range = cursor.currentSampleStorageRange
            guard range.offset >= previousEnd, range.length > 0, range.offset <= limit,
                range.length <= limit - range.offset,
                (cursor.currentChunkStorageURL ?? asset.url).resolvingSymlinksInPath()
                    == asset.url.resolvingSymlinksInPath() else { break }
            let sample = try generator.makeSampleBuffer(for: AVSampleBufferRequest(start: cursor))
            let time = sample.presentationTimeStamp
            guard sample.numSamples == 1, sample.totalSampleSize == range.length, time.isNumeric,
                time >= .zero, cursor.currentSampleDuration.isNumeric else {
                throw CocoaError(.fileReadCorruptFile)
            }
            // Decode order may differ from presentation order. Every copied
            // sample, including references, must independently fit the limit.
            try await receiver.append(CMReadySampleBuffer(unsafeBuffer: sample))
            previousEnd = range.offset + range.length
            let duration = min(max(cursor.currentSampleDuration, CMTime(value: 1, timescale: 60)),
                               CMTime(value: 1, timescale: 10))
            end = max(end ?? .zero, time + duration)
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        guard let end else { throw CocoaError(.fileReadCorruptFile) }
        return end
    }
}
