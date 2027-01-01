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
import Testing

@testable import Corta

struct AndroidRecordingTests {
    @Test("A still tail ends at stop without adding frames or moving timestamps", arguments: [1, 2, 10])
    func sparseRecording(count: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("capture.mp4")
        let output = folder.appendingPathComponent("saved.mp4")
        try await fixture(original, count: count)
        let bytes = try Data(contentsOf: original)
        let before = try await timestamps(original)
        #expect(before.count == count)
        let expected = (0..<count).map { CMTime(value: Int64($0), timescale: 60) }
        #expect(before == expected)
        let elapsed = count == 10 ? Duration.milliseconds(3050) : .milliseconds(2400)
        try Data("existing".utf8).write(to: output)
        await #expect(throws: (any Error).self) {
            try await SimulatorRecordings.validateAndPublish(original, to: output, androidElapsed: elapsed)
        }
        #expect(try Data(contentsOf: output) == Data("existing".utf8))
        #expect(try Data(contentsOf: original) == bytes)
        let retry = folder.appendingPathComponent("retry.mp4")
        try await SimulatorRecordings.validateAndPublish(original, to: retry, androidElapsed: elapsed)
        #expect(try await timestamps(retry) == before)
        let duration = try await AVURLAsset(url: retry).load(.duration)
        #expect(abs(duration.seconds - (count == 10 ? 3.05 : 2.4)) < 0.005)
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test("Without a confirmed stop or with a shorter clock interval, preserve the native movie")
    func nativeTiming() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("capture.mp4")
        try await fixture(source, count: 3)
        let bytes = try Data(contentsOf: source)
        for interval: Duration? in [nil, .milliseconds(1)] {
            let output = folder.appendingPathComponent(UUID().uuidString + ".mp4")
            try await SimulatorRecordings.validateAndPublish(source, to: output, androidElapsed: interval)
            #expect(try Data(contentsOf: output) == bytes)
        }
        try bytes.prefix(32).write(to: source)
        let output = folder.appendingPathComponent("invalid.mp4")
        await #expect(throws: (any Error).self) {
            try await SimulatorRecordings.validateAndPublish(source, to: output, androidElapsed: .seconds(3))
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    private func timestamps(_ url: URL) async throws -> [CMTime] {
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let cursor = try #require(tracks.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        var times: [CMTime] = []
        repeat { times.append(cursor.presentationTimeStamp) } while cursor.stepInDecodeOrder(byCount: 1) == 1
        return times
    }

    private func fixture(_ url: URL, count: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false],
        ])
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<count {
            let buffer = try CVMutablePixelBuffer(.init(
                pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                size: .init(width: 64, height: 64)))
            // Even ten frames can fill the encoder queue. Keep the same frame
            // and timestamp until accepted, as in SimulatorRecordingFixture.
            let frame = CVReadOnlyPixelBuffer(buffer)
            let time = CMTime(value: Int64(index), timescale: 60)
            let deadline = ContinuousClock.now + .seconds(10)
            while try !receiver.appendImmediately(frame, with: time) {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
