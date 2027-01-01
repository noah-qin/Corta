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

/// A simctl-style movie. The edit stops at five seconds, even if the
/// last encoded picture arrived much earlier.
nonisolated enum SimulatorRecordingFixture {
    static func write(_ url: URL, count: Int, movieTicks: Int64 = 3000) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.movieTimeScale = 600
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: true],
        ])
        input.mediaTimeScale = 600
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<count {
            var buffer = try CVMutablePixelBuffer(.init(
                pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 64, height: 64)))
            buffer.accessUnsafeMutableRawPlaneBytes { planes in
                let value = UInt8(truncatingIfNeeded: index * 8)
                for plane in planes { _ = plane.bytes.initializeMemory(as: UInt8.self, repeating: value) }
            }
            let time = CMTime(value: Int64(index), timescale: 15)
            try await append(CVReadOnlyPixelBuffer(buffer), at: time, to: receiver, writer: writer)
        }
        writer.endSession(atSourceTime: CMTime(value: movieTicks, timescale: 600))
        receiver.finish()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    // Even short movies can fill the encoder queue. Retry the same frame and
    // timestamp without waiting indefinitely for a suspended append.
    nonisolated(nonsending) static func append(
        _ frame: CVReadOnlyPixelBuffer, at time: CMTime,
        to receiver: AVAssetWriterInput.PixelBufferReceiver, writer: AVAssetWriter
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try !receiver.appendImmediately(frame, with: time) {
            guard writer.status == .writing, ContinuousClock.now < deadline else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

@MainActor
struct SimulatorRecordingMediaTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("A quick stop or continuous motion keeps its native duration", arguments: [1, 75])
    func completeTimeline(count: Int) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mp4")
        let output = root.appendingPathComponent("output.mp4")
        let ticks = count * 40
        try await SimulatorRecordingFixture.write(source, count: count, movieTicks: Int64(ticks))
        let original = try Data(contentsOf: source)
        #expect(try await sampleTimes(source).count == count * 2)
        #expect(try sampleTicks(original) == ticks)
        try await SimulatorRecordings.validateAndPublish(source, to: output, preserveMovieDuration: true)
        #expect(try Data(contentsOf: output) == original)
    }

    @Test("Hold the final picture until the recorded end without adding frames", arguments: [1, 4, 15])
    func editDuration(count: Int) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.mp4")
        let output = root.appendingPathComponent("output.mp4")
        try await SimulatorRecordingFixture.write(source, count: count)
        let original = try Data(contentsOf: source)
        let before = try await sampleTimes(source)
        #expect(before.count == count * 2)
        #expect(try sampleTicks(original) < 3000)
        try await SimulatorRecordings.validateAndPublish(source, to: output, preserveMovieDuration: true)
        #expect(try await sampleTimes(output) == before)
        #expect(try sampleTicks(Data(contentsOf: output)) == 3000)
        #expect(try Data(contentsOf: source) == original)
        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration)
        #expect(duration.seconds == 5)
        let reader = AVAssetImageGenerator(asset: asset)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        let last = try await reader.image(at: CMTime(value: 2999, timescale: 600))
        #expect(last.image.width == 64)
    }

    /// AVAsset.duration also includes the movie edit. Read the independent
    /// time-to-sample table of this one-track fixture, in its 600 Hz clock.
    private func sampleTicks(_ data: Data) throws -> Int {
        let start = try #require(data.range(of: Data("stts".utf8))?.upperBound)
        func word(_ offset: Int) throws -> Int {
            try #require(offset + 4 <= data.endIndex)
            return data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        let count = try word(start + 4)
        var ticks = 0
        for index in 0..<count {
            let offset = start + 8 + index * 8
            ticks += try word(offset) * word(offset + 4)
        }
        return ticks
    }

    private func sampleTimes(_ url: URL) async throws -> [CMTime] {
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let cursor = try #require(tracks.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        var times: [CMTime] = []
        repeat {
            times.append(cursor.presentationTimeStamp)
            times.append(cursor.decodeTimeStamp)
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        return times
    }

    @Test("Only a requested stop with a clean exit can change sample timing",
          arguments: [(false, true), (true, false), (true, true)])
    func exitStatus(interrupted: Bool, successful: Bool) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("saved.mp4")
        let recordings = SimulatorRecordings()
        let entry = try recordings.reserve("DEVICE", owner: "owner", destination: output)
        defer { try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent()) }
        try await SimulatorRecordingFixture.write(entry.local, count: 1)
        let original = try Data(contentsOf: entry.local)
        entry.process.executableURL = URL(fileURLWithPath: successful ? "/usr/bin/true" : "/usr/bin/false")
        try entry.process.run()
        entry.process.waitUntilExit()
        entry.interruptedHelper = interrupted
        entry.state = "recording"
        _ = try await recordings.finish("DEVICE", owner: "owner")
        let published = try Data(contentsOf: output)
        if interrupted && successful {
            #expect(try sampleTicks(published) == 3000)
        } else {
            #expect(published == original)
        }
    }

    @Test func unreadablePictureCannotBePublishedFromValidMetadata() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("bad-picture.mp4")
        let output = root.appendingPathComponent("saved.mp4")
        try await SimulatorRecordingFixture.write(source, count: 1)
        var movie = try Data(contentsOf: source)
        let tracks = try await AVURLAsset(url: source).loadTracks(withMediaType: .video)
        let cursor = try #require(tracks.first?.makeSampleCursorAtFirstSampleInDecodeOrder())
        let sample = cursor.currentSampleStorageRange
        try #require(sample.offset > 0 && sample.length > 0)
        movie.resetBytes(in: Int(sample.offset)..<Int(sample.offset + sample.length))
        try movie.write(to: source)
        #expect(try await AVURLAsset(url: source).load(.isPlayable))
        await #expect(throws: (any Error).self) {
            try await SimulatorRecordings.validateAndPublish(source, to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try Data(contentsOf: source) == movie)
    }
}
