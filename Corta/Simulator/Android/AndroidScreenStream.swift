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
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import IOSurface
import VideoToolbox
import os

/// Stateful streaming parser splitting Annex-B H.264 byte streams on
/// `0x00 0x00 0x01` and `0x00 0x00 0x00 0x01` start codes.
nonisolated struct AnnexBNALParser: Sendable {
    private var buffer = Data()

    var hasBufferedData: Bool {
        !buffer.isEmpty
    }

    mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        let bytes = Array(buffer)
        var startPositions: [(offset: Int, codeLength: Int)] = []

        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                if bytes[i + 2] == 1 {
                    startPositions.append((offset: i, codeLength: 3))
                    i += 3
                    continue
                }
                if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    startPositions.append((offset: i, codeLength: 4))
                    i += 4
                    continue
                }
            }
            i += 1
        }

        guard startPositions.count >= 2 else {
            return []
        }

        var nalUnits: [Data] = []
        nalUnits.reserveCapacity(startPositions.count - 1)
        for index in 0..<(startPositions.count - 1) {
            let start = startPositions[index].offset + startPositions[index].codeLength
            let end = startPositions[index + 1].offset
            if end > start {
                nalUnits.append(Data(bytes[start..<end]))
            }
        }

        let tailOffset = startPositions[startPositions.count - 1].offset
        buffer = Data(bytes[tailOffset...])
        return nalUnits
    }

    /// Flushes a trailing complete NAL unit when the stream goes idle so
    /// the last rendered frame never stalls waiting for the next start code.
    mutating func flushTrailing() -> Data? {
        guard !buffer.isEmpty else { return nil }
        let bytes = Array(buffer)
        var i = 0
        while i + 2 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 {
                let codeLength: Int? = if bytes[i + 2] == 1 {
                    3
                } else if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                    4
                } else {
                    nil
                }
                if let codeLength {
                    let start = i + codeLength
                    buffer.removeAll(keepingCapacity: true)
                    guard start < bytes.count else { return nil }
                    return Data(bytes[start...])
                }
            }
            i += 1
        }
        buffer.removeAll(keepingCapacity: true)
        return nil
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Zero-dependency 60 FPS Android live stream powered by
/// `adb exec-out screenrecord --output-format=h264 -` and hardware-accelerated
/// `VideoToolbox` decoding into `IOSurface`-backed `CVPixelBuffer` frames
/// fed directly into Corta's existing Metal `CAMetalLayer` renderer.
nonisolated final class AndroidScreenStream: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-stream")

    let udid: String
    private let serial: String
    private let requestedSize: CGSize
    private let onSurfaceUpdate: @Sendable (IOSurface?, UInt32) -> Void
    private let onFrame: @Sendable () -> Void
    private let onFailure: @Sendable (String) -> Void

    private let streamQueue: DispatchQueue
    private let lock = NSLock()
    private var stopped = false
    private var currentProcess: Process?
    private var sps: Data?
    private var pps: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var retainedPixelBuffer: CVPixelBuffer?
    private var didDeliverFirstFrame = false

    init(
        udid: String,
        serial: String,
        streamSize: CGSize,
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, UInt32) -> Void,
        onFrame: @escaping @Sendable () -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.udid = udid
        self.serial = serial
        self.requestedSize = Self.alignedStreamSize(streamSize)
        self.onSurfaceUpdate = onSurfaceUpdate
        self.onFrame = onFrame
        self.onFailure = onFailure
        self.streamQueue = DispatchQueue(
            label: "dev.noahqin.Corta.android-stream.\(serial)",
            qos: .userInteractive)
    }

    deinit {
        stop()
    }

    func start() {
        streamQueue.async { [weak self] in
            self?.runLoop()
        }
    }

    func stop() {
        let processToStop: Process? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            let process = currentProcess
            currentProcess = nil
            return process
        }
        if let processToStop, processToStop.isRunning {
            processToStop.terminate()
        }
        tearDownDecoder()
    }

    private func isStopped() -> Bool {
        lock.withLock { stopped }
    }

    private func runLoop() {
        guard let sdk = AndroidSDKLocator.locate() else {
            onFailure("Android SDK was not found.")
            return
        }

        var rapidFailures = 0
        var useZeroTimeLimit = true
        while !isStopped() {
            var parser = AnnexBNALParser()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: sdk.adbPath)
            var args = ["-s", serial, "exec-out", "screenrecord", "--output-format=h264", "--bit-rate", "10000000"]
            if useZeroTimeLimit {
                args += ["--time-limit", "0"]
            }
            if requestedSize.width >= 64, requestedSize.height >= 64 {
                args += ["--size", "\(Int(requestedSize.width))x\(Int(requestedSize.height))"]
            }
            args.append("-")
            process.arguments = args
            process.environment = sdk.environment
            let stdoutPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice

            lock.withLock { currentProcess = process }
            let startTime = Date()
            do {
                try process.run()
            } catch {
                lock.withLock { currentProcess = nil }
                if !isStopped() {
                    onFailure("Failed to start Android screenrecord: \(error.localizedDescription)")
                }
                return
            }

            let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timeoutTimer.schedule(deadline: .now() + .milliseconds(3500))
            timeoutTimer.setEventHandler { [weak self, weak process] in
                guard let self else { return }
                let hasFrame = self.lock.withLock { self.didDeliverFirstFrame || self.stopped }
                if !hasFrame, let process, process.isRunning {
                    Self.logger.warning("Android stream startup timed out for \(self.serial, privacy: .public)")
                    process.terminate()
                }
            }
            timeoutTimer.resume()

            let readHandle = stdoutPipe.fileHandleForReading
            let fd = readHandle.fileDescriptor
            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }

            var scratch = [UInt8](repeating: 0, count: 65536)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while !isStopped() {
                pfd.revents = 0
                let timeoutMs: Int32 = parser.hasBufferedData ? 8 : 250
                let pollResult = Darwin.poll(&pfd, 1, timeoutMs)
                if pollResult < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if pollResult == 0 {
                    if let trailing = parser.flushTrailing() {
                        handleNAL(trailing)
                    }
                    continue
                }
                if (pfd.revents & Int16(POLLIN)) != 0 {
                    let count = Darwin.read(fd, &scratch, scratch.count)
                    if count > 0 {
                        let chunk = Data(bytes: scratch, count: count)
                        let nals = parser.append(chunk)
                        for nal in nals {
                            handleNAL(nal)
                        }
                    } else if count == 0 {
                        if let trailing = parser.flushTrailing() {
                            handleNAL(trailing)
                        }
                        break
                    } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                        break
                    }
                }
                if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                    var drainedAny = false
                    while true {
                        let count = Darwin.read(fd, &scratch, scratch.count)
                        if count > 0 {
                            drainedAny = true
                            let nals = parser.append(Data(bytes: scratch, count: count))
                            for nal in nals { handleNAL(nal) }
                        } else {
                            break
                        }
                    }
                    if let trailing = parser.flushTrailing() {
                        handleNAL(trailing)
                    }
                    if !drainedAny || (pfd.revents & Int16(POLLERR | POLLNVAL)) != 0 {
                        break
                    }
                }
            }
            timeoutTimer.cancel()
            try? readHandle.close()
            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()
            lock.withLock { currentProcess = nil }

            if isStopped() { break }

            let elapsed = Date().timeIntervalSince(startTime)
            let delivered = lock.withLock { didDeliverFirstFrame }
            if useZeroTimeLimit && !delivered && process.terminationStatus != 0 {
                // Older Android releases reject `--time-limit 0`; retry with default 180s segments.
                useZeroTimeLimit = false
                parser.reset()
                continue
            }
            if process.terminationStatus == 0 && delivered && elapsed > 5 {
                // Normal screenrecord segment rollover: restart seamlessly.
                rapidFailures = 0
                parser.reset()
                continue
            }

            rapidFailures += 1
            if !delivered || rapidFailures >= 2 {
                onFailure("Android screen stream ended (status=\(process.terminationStatus)).")
                return
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func handleNAL(_ nal: Data) {
        guard let firstByte = nal.first else { return }
        let nalType = firstByte & 0x1F
        switch nalType {
        case 7:
            if sps != nal {
                sps = nal
                recreateDecoderIfReady()
            }
        case 8:
            if pps != nal {
                pps = nal
                recreateDecoderIfReady()
            }
        case 1, 5:
            decodeSliceNAL(nal)
        default:
            break
        }
    }

    private func recreateDecoderIfReady() {
        guard let sps, let pps else { return }
        tearDownDecoder()

        let spsBytes = Array(sps)
        let ppsBytes = Array(pps)
        var formatDesc: CMVideoFormatDescription?
        let status = spsBytes.withUnsafeBufferPointer { spsPtr in
            ppsBytes.withUnsafeBufferPointer { ppsPtr -> OSStatus in
                guard let spsBase = spsPtr.baseAddress, let ppsBase = ppsPtr.baseAddress else {
                    return kCMFormatDescriptionError_InvalidParameter
                }
                let parameterSets: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                let parameterSizes: [Int] = [spsPtr.count, ppsPtr.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: parameterSets,
                    parameterSetSizes: parameterSizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &formatDesc)
            }
        }
        guard status == noErr, let formatDesc else {
            Self.logger.error("CMVideoFormatDescriptionCreateFromH264ParameterSets failed: \(status)")
            return
        }

        let destinationAttrs: CFDictionary = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ] as CFDictionary

        var callbackRecord = VTDecompressionOutputCallbackRecord(
            decompressionOutputCallback: Self.decompressionCallback,
            decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())

        var session: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: nil,
            imageBufferAttributes: destinationAttrs,
            outputCallback: &callbackRecord,
            decompressionSessionOut: &session)
        guard createStatus == noErr, let session else {
            Self.logger.error("VTDecompressionSessionCreate failed: \(createStatus)")
            return
        }
        _ = VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)

        lock.withLock {
            formatDescription = formatDesc
            decompressionSession = session
        }
    }

    private func decodeSliceNAL(_ nal: Data) {
        let (session, formatDesc) = lock.withLock { (decompressionSession, formatDescription) }
        guard let session, let formatDesc else { return }

        var lengthBE = UInt32(nal.count).bigEndian
        var avccData = Data(bytes: &lengthBE, count: 4)
        avccData.append(nal)

        var blockBuffer: CMBlockBuffer?
        let createBlockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avccData.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avccData.count,
            flags: 0,
            blockBufferOut: &blockBuffer)
        guard createBlockStatus == kCMBlockBufferNoErr, let blockBuffer else { return }

        let copyStatus = avccData.withUnsafeBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: avccData.count)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = avccData.count
        let sampleStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer)
        guard sampleStatus == noErr, let sampleBuffer else { return }

        var infoFlagsOut = VTDecodeInfoFlags()
        _ = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sampleBuffer,
            flags: [],
            frameRefcon: nil,
            infoFlagsOut: &infoFlagsOut)
    }

    private func tearDownDecoder() {
        let session = lock.withLock { () -> VTDecompressionSession? in
            let current = decompressionSession
            decompressionSession = nil
            formatDescription = nil
            retainedPixelBuffer = nil
            return current
        }
        if let session {
            VTDecompressionSessionInvalidate(session)
        }
    }

    private func deliverDecodedPixelBuffer(_ pixelBuffer: CVPixelBuffer) {
        guard !isStopped(),
            let surfaceRef = CVPixelBufferGetIOSurface(pixelBuffer)
        else { return }
        let surface = surfaceRef.takeUnretainedValue()
        lock.withLock {
            // Retain the pixel buffer while Metal samples its backing IOSurface.
            retainedPixelBuffer = pixelBuffer
            didDeliverFirstFrame = true
        }
        onSurfaceUpdate(surface, 1)
        onFrame()
    }

    private static let decompressionCallback: VTDecompressionOutputCallback = {
        refCon, _, status, _, imageBuffer, _, _ in
        guard status == noErr, let refCon, let imageBuffer else { return }
        let stream = Unmanaged<AndroidScreenStream>.fromOpaque(refCon).takeUnretainedValue()
        stream.deliverDecodedPixelBuffer(imageBuffer)
    }

    static func alignedStreamSize(_ size: CGSize) -> CGSize {
        guard size.width >= 64, size.height >= 64 else { return .zero }
        let maxLongEdge: CGFloat = 1280
        let isLandscape = size.width > size.height
        let srcLong = max(size.width, size.height)
        let srcShort = min(size.width, size.height)
        let targetRatio = srcShort / srcLong

        let topLong = max(64, Int((min(srcLong, maxLongEdge) / 16).rounded(.down)) * 16)
        let minLong = max(64, topLong - 256)

        var bestLong = topLong
        var bestShort = max(64, Int((CGFloat(topLong) * targetRatio / 16).rounded()) * 16)
        var bestError = abs((CGFloat(bestShort) / CGFloat(bestLong)) - targetRatio)

        for candidateLong in stride(from: topLong, through: minLong, by: -16) {
            let candidateShort = max(64, Int((CGFloat(candidateLong) * targetRatio / 16).rounded()) * 16)
            let error = abs((CGFloat(candidateShort) / CGFloat(candidateLong)) - targetRatio)
            if error + 1e-6 < bestError {
                bestError = error
                bestLong = candidateLong
                bestShort = candidateShort
            }
        }

        return isLandscape
            ? CGSize(width: bestLong, height: bestShort)
            : CGSize(width: bestShort, height: bestLong)
    }
}
