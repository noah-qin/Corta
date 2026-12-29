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

/// The numeric parameters of a CSI sequence.
///
/// Fixed capacity and no heap storage: a parameter list is a value the parser
/// hands to the performer, and the parse path allocates nothing
/// (`PERFORMANCE.md` §3).
///
/// Both caps are from `SECURITY.md` §3. The stream that supplies them is
/// hostile, and `CSI 1;1;1;…;1 m` with a million parameters must cost a
/// bounded amount of memory and a bounded amount of time.
public struct Parameters: Equatable, Sendable {
    /// xterm's limit. Parameters beyond it are ignored, and the sequence is
    /// still dispatched with the ones that fit.
    public static let maxCount = 16

    /// Values saturate here rather than wrapping. A clamped parameter is
    /// clamped again against the screen by whoever uses it.
    public static let maxValue: UInt16 = 65535

    private var values = InlineArray<16, UInt16>(repeating: 0)

    /// How many parameters were written, including omitted ones — `CSI ;5H`
    /// has two.
    public private(set) var count = 0

    /// True once a sequence tried to supply more than `maxCount`.
    public private(set) var didOverflow = false

    /// Bit `i` set: parameter `i` followed a colon, a sub-parameter of the
    /// one before it (`SGR 4:3`, ITU T.416's `38:2::r:g:b`).
    private var subparameterMask: UInt16 = 0

    /// Missing parameters usually default to zero, but a colour component
    /// must be explicit. Keep this separate from the numeric defaults.
    private var omittedMask: UInt16 = 0

    func isOmitted(_ index: Int) -> Bool {
        omittedMask & (1 << index) != 0
    }

    public init() {}

    public init(_ values: [UInt16]) {
        for (index, value) in values.enumerated() {
            if index > 0 { separate() }
            for digit in String(value).utf8 {
                accumulate(digit - UInt8(ascii: "0"))
            }
            // A literal zero has no digits that change the slot, but it must
            // still count as a written parameter.
            if count == 0 { count = 1 }
        }
    }

    /// Parameters given with colons and the indices that followed one, for
    /// tests: `Parameters([4, 3], subparameters: [1])` is `4:3`.
    public init(_ values: [UInt16], subparameters: Set<Int>) {
        self.init(values, subparameters: subparameters, omitted: [])
    }

    init(_ values: [UInt16], subparameters: Set<Int>, omitted: Set<Int>) {
        self.init(values)
        for index in omitted where index >= 0 && index < count && values[index] == 0 {
            omittedMask |= 1 << index
        }
        for index in subparameters where index > 0 && index < count {
            subparameterMask |= 1 << UInt16(index)
        }
    }

    /// Whether parameter `index` followed a colon.
    public func isSubparameter(_ index: Int) -> Bool {
        index > 0 && index < min(count, Self.maxCount) && subparameterMask & (1 << UInt16(index)) != 0
    }

    public var hasSubparameters: Bool { subparameterMask != 0 }

    public subscript(index: Int) -> UInt16 {
        guard index >= 0, index < count, index < Self.maxCount else { return 0 }
        return values[index]
    }

    /// A parameter, with the sequence's default substituted where it was
    /// omitted or written as zero — which for almost every CSI sequence is
    /// what a zero means.
    public func value(_ index: Int, default fallback: Int) -> Int {
        let raw = self[index]
        return raw == 0 ? fallback : Int(raw)
    }

    // MARK: - Parsing

    mutating func accumulate(_ digit: UInt8) {
        guard !didOverflow else { return }
        if count == 0 { count = 1 }
        let index = count - 1
        omittedMask &= ~(1 << index)
        let value = UInt32(values[index]) * 10 + UInt32(digit)
        values[index] = value > UInt32(Self.maxValue) ? Self.maxValue : UInt16(value)
    }

    mutating func separate() {
        guard !didOverflow else { return }
        if count == 0 {
            count = 1
            omittedMask = 1
        }
        guard count < Self.maxCount else {
            didOverflow = true
            return
        }
        count += 1
        values[count - 1] = 0
        omittedMask |= 1 << (count - 1)
    }

    /// A colon: a separator whose next parameter belongs to this one.
    mutating func separateSubparameter() {
        separate()
        // Past the last slot the colon is still recorded, as bit 0 (which no
        // index reads), so a non-SGR sequence carrying it is still dropped.
        subparameterMask |= didOverflow ? 1 : 1 << UInt16(count - 1)
    }

    @inline(__always)
    mutating func setFastValue(_ value: UInt16, at index: Int) {
        values[index] = value
    }

    @inline(__always)
    mutating func finalizeFast(count: Int, didOverflow: Bool) {
        self.count = count
        self.didOverflow = didOverflow
        self.subparameterMask = 0
        self.omittedMask = 0
    }

    @inline(__always)
    mutating func reset() {
        count = 0
        didOverflow = false
        subparameterMask = 0
        omittedMask = 0
        values[0] = 0
    }

    public static func == (lhs: Parameters, rhs: Parameters) -> Bool {
        guard lhs.count == rhs.count, lhs.didOverflow == rhs.didOverflow,
            lhs.subparameterMask == rhs.subparameterMask, lhs.omittedMask == rhs.omittedMask
        else { return false }
        for index in 0..<min(lhs.count, maxCount) where lhs.values[index] != rhs.values[index] {
            return false
        }
        return true
    }
}

/// The intermediate bytes (0x20–0x2F) of an escape or CSI sequence — the
/// `$` of `CSI $ p`, the `(` of `ESC ( B`.
///
/// Two is xterm's limit; a third sends the sequence to the ignore state,
/// which is the safe reading of an unknown sequence (`SECURITY.md` §3).
public struct Intermediates: Equatable, Sendable {
    public private(set) var first: UInt8 = 0
    public private(set) var second: UInt8 = 0
    public private(set) var count = 0

    public init() {}

    public init(_ bytes: [UInt8]) {
        for byte in bytes { _ = collect(byte) }
    }

    public subscript(index: Int) -> UInt8 {
        switch index {
        case 0 where count > 0: return first
        case 1 where count > 1: return second
        default: return 0
        }
    }

    /// Returns false when the sequence has more intermediates than can be
    /// held, and must therefore be ignored.
    mutating func collect(_ byte: UInt8) -> Bool {
        switch count {
        case 0: first = byte
        case 1: second = byte
        default: return false
        }
        count += 1
        return true
    }

    mutating func reset() {
        self = Intermediates()
    }
}

/// A parsed CSI sequence, as handed to the performer.
public struct CSISequence: Equatable, Sendable {
    public var parameters: Parameters
    public var intermediates: Intermediates
    /// The private-marker byte (0x3C–0x3F): `?` in `CSI ? 1049 h`, `>` in
    /// `CSI > c`. Zero when the sequence has none.
    public var privateMarker: UInt8
    /// The final byte (0x40–0x7E) that names the sequence.
    public var final: UInt8

    public init(
        parameters: Parameters = Parameters(),
        intermediates: Intermediates = Intermediates(),
        privateMarker: UInt8 = 0,
        final: UInt8
    ) {
        self.parameters = parameters
        self.intermediates = intermediates
        self.privateMarker = privateMarker
        self.final = final
    }
}
