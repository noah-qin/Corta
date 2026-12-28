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

/// Packed per-scalar flags for the Basic Multilingual Plane (0x0000...0xFFFF),
/// replacing separate control, concealing, width and ambiguous lookups with a
/// single table load.
enum BMPProperty {
    static let widthMask: UInt8 = 0b0000_0011
    static let control: UInt8 = 0b0000_0100
    static let concealing: UInt8 = 0b0000_1000
    static let ambiguous: UInt8 = 0b0001_0000
    static let surrogate: UInt8 = 0b0010_0000
    static let controlOrSurrogate: UInt8 = control | surrogate
}

private let bmpPropertiesTable: [UInt8] = (0..<0x10000).map { raw in
    let value = UInt32(raw)
    if (0xD800...0xDFFF).contains(value) {
        return BMPProperty.surrogate
    }
    var flags = UInt8(searchedDisplayWidth(of: value))
    if value < 0x20 || (0x7F...0x9F).contains(value) {
        flags |= BMPProperty.control
    }
    if ConcealingScalars.contains(value) {
        flags |= BMPProperty.concealing
    }
    if Grid.isAmbiguous(value) {
        flags |= BMPProperty.ambiguous
    }
    return flags
}

@inline(__always)
func bmpProperties(for scalar: UInt32) -> UInt8 {
    bmpPropertiesTable[Int(scalar)]
}

/// Emoji and symbols in the supplementary plane recur heavily in status
/// output. Lazily spend 3 KiB on the same generated width data as the BMP.
private let symbolWidths: [UInt8] = (0x1F000...0x1FBFF).map {
    UInt8(searchedDisplayWidth(of: UInt32($0)))
}

@inline(__always)
func supplementaryWidth(of scalar: Unicode.Scalar) -> Int {
    if (0x1F000...0x1FBFF).contains(scalar.value) {
        return Int(symbolWidths[Int(scalar.value) - 0x1F000])
    }
    return displayWidth(of: scalar)
}
