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

import CortaTerminal
import Foundation
import Testing

@testable import Corta

/// Raw Kitty frames (`f=24` and `f=32`) become premultiplied BGRA. Opaque
/// pixels are a channel swap; any other alpha stays within one level of the
/// previous float rounding.
@Suite("Kitty raw decode")
struct KittyRawDecodeTests {
    private static func image(format: Int, width: Int, height: Int, bytes: [UInt8]) throws -> KittyGraphics.ImageData {
        var terminal = Terminal(rows: 4, columns: 40)
        let payload = Data(bytes).base64EncodedString()
        terminal.feed(Array("\u{1B}_Ga=t,f=\(format),s=\(width),v=\(height);\(payload)\u{1B}\\".utf8))
        let placement = try #require(terminal.grid.imagePlacements.orderedPlacements().first)
        return try #require(terminal.grid.imagePlacements.image(placement.imageID))
    }

    /// The premultiplication this path used to do, one float per channel.
    private static func reference(_ bytes: [UInt8], width: Int, height: Int, bytesPerPixel: Int) -> [UInt8] {
        var decoded = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in 0..<(width * height) {
            let source = pixel * bytesPerPixel
            let destination = pixel * 4
            let alpha: UInt8 = bytesPerPixel == 4 ? bytes[source + 3] : 255
            let factor = Float(alpha) / 255
            decoded[destination] = UInt8((Float(bytes[source + 2]) * factor).rounded())
            decoded[destination + 1] = UInt8((Float(bytes[source + 1]) * factor).rounded())
            decoded[destination + 2] = UInt8((Float(bytes[source]) * factor).rounded())
            decoded[destination + 3] = alpha
        }
        return decoded
    }

    private static func expectClose(_ actual: [UInt8], _ expected: [UInt8], exactAlpha: Bool = true) {
        #expect(actual.count == expected.count)
        for index in 0..<min(actual.count, expected.count) {
            if exactAlpha, index % 4 == 3 {
                #expect(actual[index] == expected[index])
            } else {
                #expect(abs(Int(actual[index]) - Int(expected[index])) <= 1)
            }
        }
    }

    @Test("f=24 expands to opaque BGRA")
    func rgbIsOpaqueBGRA() throws {
        let width = 5
        let height = 3
        var bytes: [UInt8] = []
        for pixel in 0..<(width * height) {
            bytes.append(UInt8(pixel))
            bytes.append(UInt8(255 - pixel))
            bytes.append(UInt8(pixel * 3))
        }
        let decoded = try #require(KittyImageRenderer.decode(try Self.image(
            format: 24, width: width, height: height, bytes: bytes)))
        let expected = Self.reference(bytes, width: width, height: height, bytesPerPixel: 3)
        #expect(decoded.bgra == expected)
        #expect(decoded.bgra[0] == bytes[2])
        #expect(decoded.bgra[3] == 255)
    }

    @Test("opaque f=32 is a channel swap")
    func opaqueRGBAIsExact() throws {
        let width = 17
        let height = 2
        var bytes: [UInt8] = []
        for pixel in 0..<(width * height) {
            bytes.append(contentsOf: [UInt8(pixel), UInt8(80 + pixel), UInt8(200 - pixel), 255])
        }
        let decoded = try #require(KittyImageRenderer.decode(try Self.image(
            format: 32, width: width, height: height, bytes: bytes)))
        #expect(decoded.bgra == Self.reference(bytes, width: width, height: height, bytesPerPixel: 4))
    }

    @Test("translucent f=32 stays within a level of float premultiplication")
    func translucentRGBAStaysWithinOneLevel() throws {
        let width = 16
        let height = 4
        var bytes: [UInt8] = []
        for pixel in 0..<(width * height) {
            let alpha: UInt8 = pixel % width == 0 ? 255 : UInt8((pixel * 17) % 256)
            bytes.append(contentsOf: [UInt8(pixel * 3), UInt8(255 - pixel), UInt8(pixel), alpha])
        }
        // One fully opaque row, then rows that are not, so both paths run.
        for column in 0..<width { bytes[column * 4 + 3] = 255 }
        let decoded = try #require(KittyImageRenderer.decode(try Self.image(
            format: 32, width: width, height: height, bytes: bytes)))
        let expected = Self.reference(bytes, width: width, height: height, bytesPerPixel: 4)
        Self.expectClose(decoded.bgra, expected)
        // Alpha 0 and 255 never round.
        #expect(decoded.bgra[3] == 255)
        #expect(decoded.bgra[0] == bytes[2])
    }

    @Test("alpha 0 premultiplies to zero")
    func clearPixelsAreZero() throws {
        let bytes = [UInt8](repeating: 0, count: 2 * 2 * 4).enumerated().map { index, _ in
            index % 4 == 3 ? 0 : UInt8(200)
        }
        let decoded = try #require(KittyImageRenderer.decode(try Self.image(
            format: 32, width: 2, height: 2, bytes: bytes)))
        #expect(decoded.bgra == Self.reference(bytes, width: 2, height: 2, bytesPerPixel: 4))
        #expect(decoded.bgra.allSatisfy { $0 == 0 })
    }
}
