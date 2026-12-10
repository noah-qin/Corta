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

import Accelerate
import CortaTerminal
import Foundation

/// Kitty image payloads to premultiplied BGRA pixels: raw formats here,
/// PNG and GIF in the sandboxed decoder process.
nonisolated extension KittyImageRenderer {
    /// Premultiplied bgra plus real dimensions, which for PNG may differ from
    /// `s=`/`v=`. Internal for the `decodeImage` hook.
    struct DecodedImage {
        var width: Int
        var height: Int
        var pixels: ImageDecoderProcess.SharedPixels?
        var bgra: [UInt8] { pixels?.packedBytes(width: width, height: height) ?? [] }
        init(width: Int, height: Int, pixels: ImageDecoderProcess.SharedPixels) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }
    }

    /// How a decode ended. The client was told OK long ago, so an image that
    /// failed for a reason of the moment was simply gone until sent again.
    enum DecodeOutcome {
        case decoded(DecodedImage)
        /// The bytes themselves: not an image, or past the caps. Never retried.
        case refused
        /// Nothing about the bytes: the mapping budget, a descriptor, the
        /// helper not starting or running out of time. Retried with backoff.
        case unavailable

        var isUnavailable: Bool {
            if case .unavailable = self { return true }
            return false
        }
    }

    /// Tries after the first failure; the delay doubles from `transientRetryDelay`.
    static let maximumTransientRetries = 3
    static let transientRetryDelay: TimeInterval = 0.5

    static func decode(_ data: KittyGraphics.ImageData, alignment: Int = 256) -> DecodedImage? {
        guard case .decoded(let image) = decodeOutcome(data, alignment: alignment) else { return nil }
        return image
    }

    static func decodeOutcome(_ data: KittyGraphics.ImageData, alignment: Int = 256) -> DecodeOutcome {
        switch data.format {
        case .rgb:
            return decodeRaw(data, bytesPerPixel: 3, alignment: alignment)
        case .rgba:
            return decodeRaw(data, bytesPerPixel: 4, alignment: alignment)
        case .png:
            return decodePNGOutcome(data.bytes, alignment: alignment)
        case .gif:
            guard data.bytes.starts(with: Array("GIF87a".utf8)) || data.bytes.starts(with: Array("GIF89a".utf8))
            else { return .refused }
            return outcome(of: ImageDecoderProcess.decodeOutcome(data.bytes, alignment: alignment, allowGIF: true))
        }
    }

    private static func outcome(of result: ImageDecoderProcess.Outcome) -> DecodeOutcome {
        switch result {
        case .decoded(let decoded):
            .decoded(DecodedImage(width: decoded.width, height: decoded.height, pixels: decoded.pixels))
        case .refused: .refused
        case .unavailable: .unavailable
        }
    }

    private static func decodeRaw(
        _ data: KittyGraphics.ImageData, bytesPerPixel: Int,
        alignment: Int
    ) -> DecodeOutcome {
        let width = data.width
        let height = data.height
        guard KittyGraphics.dimensionsFit(width: width, height: height),
            data.bytes.count == width * height * bytesPerPixel
        else { return .refused }
        guard let pixels = ImageDecoderProcess.SharedPixels(
            width: width, height: height, alignment: alignment, shared: false)
        else { return .unavailable }
        let destination = pixels.address.assumingMemoryBound(to: UInt8.self)
        data.bytes.withUnsafeBufferPointer { source in
            guard let sourceBase = source.baseAddress else { return }
            if bytesPerPixel == 3 {
                // f=24 is opaque RGB. Swap into BGRA; there is no alpha to scale.
                Self.expandRGB(sourceBase, destination, width: width, height: height, bytesPerRow: pixels.bytesPerRow)
            } else {
                Self.premultiplyRGBA(
                    sourceBase, destination, width: width, height: height, bytesPerRow: pixels.bytesPerRow)
            }
        }
        return .decoded(DecodedImage(width: width, height: height, pixels: pixels))
    }

    /// RGB (`f=24`) to opaque BGRA, one row at a time.
    private static func expandRGB(
        _ source: UnsafePointer<UInt8>, _ destination: UnsafeMutablePointer<UInt8>,
        width: Int, height: Int, bytesPerRow: Int
    ) {
        var sourceIndex = 0
        for row in 0..<height {
            let rowDestination = destination.advanced(by: row * bytesPerRow)
            for column in 0..<width {
                rowDestination[column * 4] = source[sourceIndex + 2]
                rowDestination[column * 4 + 1] = source[sourceIndex + 1]
                rowDestination[column * 4 + 2] = source[sourceIndex]
                rowDestination[column * 4 + 3] = 255
                sourceIndex += 3
            }
        }
    }

    /// RGBA to premultiplied BGRA. An opaque row is a channel swap. Any other
    /// alpha uses integer premultiplication, `(channel * alpha + 127) / 255`,
    /// which matches the previous per-pixel float rounding for every channel
    /// and alpha.
    private static func premultiplyRGBA(
        _ source: UnsafePointer<UInt8>, _ destination: UnsafeMutablePointer<UInt8>,
        width: Int, height: Int, bytesPerRow: Int
    ) {
        let sourceRowBytes = width * 4
        for row in 0..<height {
            let rowSource = source.advanced(by: row * sourceRowBytes)
            let rowDestination = destination.advanced(by: row * bytesPerRow)
            if rowIsOpaque(rowSource, width: width) {
                swapOpaqueRow(rowSource, rowDestination, width: width)
            } else {
                premultiplyRow(rowSource, rowDestination, width: width)
            }
        }
    }

    private static func rowIsOpaque(_ source: UnsafePointer<UInt8>, width: Int) -> Bool {
        for column in 0..<width where source[column * 4 + 3] != 255 { return false }
        return true
    }

    private static func swapOpaqueRow(
        _ source: UnsafePointer<UInt8>, _ destination: UnsafeMutablePointer<UInt8>, width: Int
    ) {
        var sourceBuffer = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: source), height: 1,
            width: vImagePixelCount(width), rowBytes: width * 4)
        var destinationBuffer = vImage_Buffer(
            data: destination, height: 1, width: vImagePixelCount(width), rowBytes: width * 4)
        // RGBA -> BGRA. Alpha stays put.
        let map: [UInt8] = [2, 1, 0, 3]
        let error: vImage_Error = map.withUnsafeBufferPointer { map in
            guard let permute = map.baseAddress else { return kvImageInvalidParameter }
            return vImagePermuteChannels_ARGB8888(
                &sourceBuffer, &destinationBuffer, permute, vImage_Flags(kvImageNoFlags))
        }
        if error != kvImageNoError {
            for column in 0..<width {
                destination[column * 4] = source[column * 4 + 2]
                destination[column * 4 + 1] = source[column * 4 + 1]
                destination[column * 4 + 2] = source[column * 4]
                destination[column * 4 + 3] = 255
            }
        }
    }

    private static func premultiplyRow(
        _ source: UnsafePointer<UInt8>, _ destination: UnsafeMutablePointer<UInt8>, width: Int
    ) {
        for column in 0..<width {
            let sourceOffset = column * 4
            let destinationOffset = column * 4
            let alpha = source[sourceOffset + 3]
            destination[destinationOffset] = premultiplied(source[sourceOffset + 2], alpha: alpha)
            destination[destinationOffset + 1] = premultiplied(source[sourceOffset + 1], alpha: alpha)
            destination[destinationOffset + 2] = premultiplied(source[sourceOffset], alpha: alpha)
            destination[destinationOffset + 3] = alpha
        }
    }

    /// Round-to-nearest integer premultiplication. Alpha 0 and 255 are exact.
    @inline(__always)
    private static func premultiplied(_ channel: UInt8, alpha: UInt8) -> UInt8 {
        UInt8((UInt16(channel) * UInt16(alpha) + 127) / 255)
    }

    /// The eight bytes every PNG starts with (RFC 2083 §3.1).
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// `f=100` is PNG and nothing else. `CGImageSource` sniffs content, so
    /// unchecked any output could reach every ImageIO parser — TIFF, PSD,
    /// HEIC and the rest — under the name of a PNG: the signature is checked
    /// here, and the decoder process pins the type and the header's
    /// dimensions before it decodes. ImageIO itself runs only in that
    /// process, sandboxed (`ImageDecoderProcess`).
    static func decodePNG(_ bytes: [UInt8], alignment: Int = 256) -> DecodedImage? {
        guard case .decoded(let image) = decodePNGOutcome(bytes, alignment: alignment) else { return nil }
        return image
    }

    private static func decodePNGOutcome(_ bytes: [UInt8], alignment: Int) -> DecodeOutcome {
        guard bytes.starts(with: pngSignature) else { return .refused }
        return outcome(of: ImageDecoderProcess.decodeOutcome(bytes, alignment: alignment))
    }
}
