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

/// The protobuf subset of the emulator's `emulator_controller.proto`
/// (`$ANDROID_HOME/emulator/lib`) that Corta speaks.
nonisolated enum AndroidEmulatorMessages {
    enum KeyAction: UInt64 {
        case down = 0
        case up = 1
        case press = 2
    }

    enum Mode: UInt64, Sendable { case phone, foldable, tablet, desktop }
    enum Posture: UInt64, Sendable { case closed = 1, halfOpen, open, flipped, tent }

    struct Display: Equatable, Sendable {
        var rotation: Int?
        var folded: CGRect?
        var mode: Mode?
        var modeSize: CGSize?

        mutating func resolveMode(using sizes: [Mode: CGSize]) {
            guard !sizes.isEmpty else { return }
            // Proto3 omits the zero-valued PHONE enum.
            if mode == nil && sizes[.phone] != nil { mode = .phone }
            modeSize = mode.flatMap { sizes[$0] }
        }

        var orientation: SimctlManager.PhysicalOrientation? {
            switch rotation {
            case 0: .portrait
            case 1: .landscapeLeft
            case 2: .portraitUpsideDown
            case 3: .landscapeRight
            default: nil
            }
        }
    }

    struct Frame: Equatable, Sendable {
        /// Zero while the display is off.
        var width = 0
        var height = 0
        var sequence: UInt64 = 0
        var timestampUs: UInt64 = 0
        var display = Display()
    }

    /// `TouchEvent` with one finger; zero pressure lifts it.
    static func touch(x: Int, y: Int, pressed: Bool, id: UInt64 = 0) -> [UInt8] {
        var contact = field(1, varint: UInt64(max(0, x)))
        contact += field(2, varint: UInt64(max(0, y)))
        if id > 0 { contact += field(3, varint: id) }
        contact += field(4, varint: pressed ? 512 : 0)
        return field(1, bytes: contact)
    }

    /// `KeyboardEvent` naming a W3C key value such as `Power` or `GoBack`.
    static func key(_ name: String, action: KeyAction) -> [UInt8] {
        field(2, varint: action.rawValue) + field(4, bytes: Array(name.utf8))
    }

    static func clipboard(_ text: String) -> [UInt8] {
        field(1, bytes: Array(text.utf8))
    }

    /// Keyboard event typing printable ASCII.
    static func text(_ text: String) -> [UInt8] {
        field(5, bytes: Array(text.utf8))
    }

    /// `ImageFormat` asking for RGBA8888 frames written to a mapped file.
    static func imageFormat(width: Int, height: Int, mmapURL: String) -> [UInt8] {
        let transport = field(1, varint: 1) + field(2, bytes: Array(mmapURL.utf8))
        return field(1, varint: 1)
            + field(3, varint: UInt64(width))
            + field(4, varint: UInt64(height))
            + field(6, bytes: transport)
    }

    /// Reads the size and sequence number out of an `Image` reply.
    static func frame(from message: ArraySlice<UInt8>) -> Frame? {
        var frame = Frame()
        var reader = ProtobufReader(bytes: message)
        while let (number, value) = reader.next() {
            switch (number, value) {
            case (1, .bytes(let format)):
                guard parseFormat(format, into: &frame) else { return nil }
            case (6, .varint(let stamp)):
                frame.timestampUs = stamp
            case (5, .varint(let sequence)):
                frame.sequence = sequence
            default:
                break
            }
        }
        return reader.failed ? nil : frame
    }

    private static func parseFormat(_ bytes: ArraySlice<UInt8>, into frame: inout Frame) -> Bool {
        var reader = ProtobufReader(bytes: bytes)
        while let (tag, value) = reader.next() {
            switch (tag, value) {
            case (2, .bytes(let data)):
                guard let values = fields(data) else { return false }
                let angle = values[1] ?? 0
                guard angle < 4 else { return false }
                frame.display.rotation = Int(angle)
            case (3, .varint(let width)) where width <= 16_384: frame.width = Int(width)
            case (4, .varint(let height)) where height <= 16_384: frame.height = Int(height)
            case (7, .bytes(let data)):
                guard let region = fields(data), region.values.allSatisfy({ $0 <= 16_384 }) else { return false }
                if let w = region[1], let h = region[2], w > 0, h > 0 {
                    frame.display.folded = CGRect(x: Int(region[3] ?? 0), y: Int(region[4] ?? 0),
                                                  width: Int(w), height: Int(h))
                }
            case (8, .varint(let mode)): frame.display.mode = Mode(rawValue: mode)
            default: break
            }
        }
        return !reader.failed
    }

    static func displayMode(_ data: [UInt8]) -> Mode? {
        guard let values = fields(data[...]), data.isEmpty || values[1] != nil else { return nil }
        return Mode(rawValue: values[1] ?? 0)
    }

    static func displayModeRequest(_ mode: Mode) -> [UInt8] {
        mode == .phone ? [] : field(1, varint: mode.rawValue)
    }

    private static func fields(_ data: ArraySlice<UInt8>) -> [UInt64: UInt64]? {
        var reader = ProtobufReader(bytes: data)
        var result: [UInt64: UInt64] = [:]
        while let (tag, value) = reader.next() {
            if case .varint(let number) = value { result[tag] = number }
        }
        return reader.failed ? nil : result
    }

    static func nested(_ tag: UInt64, in data: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        var reader = ProtobufReader(bytes: data)
        while let (number, value) = reader.next() {
            if number == tag, case .bytes(let bytes) = value { return bytes }
        }
        return nil
    }

    static func posture(_ data: ArraySlice<UInt8>) -> Posture? {
        guard let number = fields(data)?[3] else { return nil }
        return Posture(rawValue: number)
    }

    static func physical(_ target: UInt64, _ values: [Float]) -> [UInt8] {
        let packed = values.flatMap { value in withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) } }
        return field(1, varint: target) + field(3, bytes: field(1, bytes: packed)) + field(4, varint: 1)
    }

    static func gps(_ latitude: Double, _ longitude: Double) -> [UInt8] {
        let lat = withUnsafeBytes(of: latitude.bitPattern.littleEndian) { Array($0) }
        let lon = withUnsafeBytes(of: longitude.bitPattern.littleEndian) { Array($0) }
        return [17] + lat + [25] + lon + field(7, varint: 6)
    }

    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    static func field(_ number: UInt64, varint value: UInt64) -> [UInt8] {
        varint(number << 3) + varint(value)
    }

    static func field(_ number: UInt64, bytes: [UInt8]) -> [UInt8] {
        varint(number << 3 | 2) + varint(UInt64(bytes.count)) + bytes
    }

    private struct ProtobufReader {
        enum Value {
            case varint(UInt64)
            case bytes(ArraySlice<UInt8>)
            case fixed
        }

        var bytes: ArraySlice<UInt8>
        var failed = false

        mutating func next() -> (UInt64, Value)? {
            guard !bytes.isEmpty, !failed, let tag = readVarint() else { return nil }
            switch tag & 0x7 {
            case 0:
                guard let value = readVarint() else { return nil }
                return (tag >> 3, .varint(value))
            case 2:
                guard let length = readVarint(), length <= bytes.count else { return fail() }
                let slice = bytes.prefix(Int(length))
                bytes = bytes.dropFirst(Int(length))
                return (tag >> 3, .bytes(slice))
            case 1, 5:
                let length = tag & 0x7 == 1 ? 8 : 4
                guard bytes.count >= length else { return fail() }
                bytes = bytes.dropFirst(length)
                return (tag >> 3, .fixed)
            default:
                return fail()
            }
        }

        private mutating func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while let byte = bytes.popFirst(), shift < 64 {
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            failed = true
            return nil
        }

        private mutating func fail() -> (UInt64, Value)? {
            failed = true
            return nil
        }
    }
}
