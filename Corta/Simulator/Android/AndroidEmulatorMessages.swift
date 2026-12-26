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

    struct Frame: Equatable {
        /// Zero while the display is off.
        var width = 0
        var height = 0
        var sequence: UInt64 = 0
    }

    /// `TouchEvent` with one finger; zero pressure lifts it.
    static func touch(x: Int, y: Int, pressed: Bool) -> [UInt8] {
        var contact = field(1, varint: UInt64(max(0, x)))
        contact += field(2, varint: UInt64(max(0, y)))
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
                var inner = ProtobufReader(bytes: format)
                while let (innerNumber, innerValue) = inner.next() {
                    if case .varint(let raw) = innerValue, raw <= 16_384 {
                        if innerNumber == 3 { frame.width = Int(raw) }
                        if innerNumber == 4 { frame.height = Int(raw) }
                    }
                }
            case (5, .varint(let sequence)):
                frame.sequence = sequence
            default:
                break
            }
        }
        return reader.failed ? nil : frame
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

    private static func field(_ number: UInt64, varint value: UInt64) -> [UInt8] {
        varint(number << 3) + varint(value)
    }

    private static func field(_ number: UInt64, bytes: [UInt8]) -> [UInt8] {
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
