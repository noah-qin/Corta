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

/// What a parser tells its performer. The parser only recognises shapes;
/// what `CSI 2 J` means is the performer's, which is what lets the state
/// machine be tested against bytes alone.
///
/// Every requirement has a default no-op: an unimplemented sequence must be
/// ignored cleanly (`SECURITY.md` §3), since `xterm-256color` invites
/// sequences Corta does not have.
public protocol ParserPerformer {
    mutating func print(_ scalar: UInt32)

    /// A run of printable ASCII in the ground state — one call instead of a
    /// dispatch per byte on the common path.
    mutating func printASCII(_ bytes: ArraySlice<UInt8>)

    /// A run of two or more whole three-byte sequences for CJK
    /// ideographs and spacing kana in the ground state, already validated by
    /// the parser: `bytes.count` is a multiple of three.
    mutating func printCJK(_ bytes: ArraySlice<UInt8>)

    /// Repeated identical box-drawing characters in U+2500...U+257F.
    mutating func printBoxDrawing(_ scalar: UInt32, count: Int)

    /// `count` U+FFFD in a row, one for each byte of a run that is malformed
    /// UTF-8 on its own (a stray continuation, `C0`, `C1`, `F5`–`FF`) in the
    /// ground state: what `print(UTF8Decoder.replacement)` would get as many
    /// times.
    mutating func printReplacements(_ count: Int)

    /// A C0 control that acts immediately.
    mutating func execute(_ control: UInt8)

    mutating func escapeDispatch(intermediates: Intermediates, final: UInt8)

    mutating func csiDispatch(_ sequence: CSISequence)

    /// Raw bytes, bounded by `Parser.maxStringLength`: a payload is not
    /// necessarily text. OSC strings share that bound, except the image and
    /// clipboard forms `Parser.oscString` names.
    mutating func dcsDispatch(_ bytes: ArraySlice<UInt8>)

    mutating func oscDispatch(_ bytes: ArraySlice<UInt8>)
    mutating func oscDiscarded()

    /// How long an OSC 1337 `File=` string may grow, asked once as it
    /// begins: the image budget left, so a refused image is never buffered
    /// whole first. At most `Parser.maxInlineImageStringLength`.
    mutating func inlineImageStringLimit() -> Int

    /// Raw bytes, bounded by `Parser.maxAPCStringLength`; Kitty graphics is
    /// the one user.
    mutating func apcDispatch(_ bytes: ArraySlice<UInt8>)

    /// The APC payload, owned. The parser will not read `buffer` again.
    /// The default dispatches the slice and clears it. A performer that
    /// keeps the bytes moves the storage instead of copying it.
    mutating func apcDispatch(consuming buffer: inout [UInt8])

    /// Asked right after an APC or OSC image dispatch by `Parser.parse(_:performer:stoppingAfterAPC:)`:
    /// true stops the parse there, so the caller can finish what the
    /// dispatch began before any later byte is applied.
    var requestsStopAfterAPC: Bool { get }
}

extension ParserPerformer {
    public var requestsStopAfterAPC: Bool { false }

    public mutating func printASCII(_ bytes: ArraySlice<UInt8>) {
        for byte in bytes { print(UInt32(byte)) }
    }

    public mutating func printBoxDrawing(_ scalar: UInt32, count: Int) {
        for _ in 0..<count { print(scalar) }
    }

    public mutating func printReplacements(_ count: Int) {
        for _ in 0..<count { print(UTF8Decoder.replacement) }
    }

    public mutating func printCJK(_ bytes: ArraySlice<UInt8>) {
        var index = bytes.startIndex
        while index + 2 < bytes.endIndex {
            print(
                UInt32(bytes[index] & 0x0F) << 12 | UInt32(bytes[index + 1] & 0x3F) << 6
                    | UInt32(bytes[index + 2] & 0x3F))
            index += 3
        }
    }

    public mutating func escapeDispatch(intermediates: Intermediates, final: UInt8) {}
    public mutating func csiDispatch(_ sequence: CSISequence) {}
    public mutating func dcsDispatch(_ bytes: ArraySlice<UInt8>) {}
    public mutating func oscDispatch(_ bytes: ArraySlice<UInt8>) {}
    public mutating func oscDiscarded() {}
    public mutating func inlineImageStringLimit() -> Int { Parser.maxInlineImageStringLength }
    public mutating func apcDispatch(_ bytes: ArraySlice<UInt8>) {}

    public mutating func apcDispatch(consuming buffer: inout [UInt8]) {
        apcDispatch(buffer[...])
        buffer.removeAll(keepingCapacity: true)
    }
}
