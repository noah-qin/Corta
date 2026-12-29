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

extension Parser {
    public mutating func parse<P: ParserPerformer>(
        _ bytes: some Sequence<UInt8>,
        performer: inout P
    ) {
        for byte in bytes { advance(byte, performer: &performer) }
    }

    /// Contiguous input gets an ASCII-run fast path. PTY reads arrive as
    /// slices of the reader's batch buffer and the benchmark as `[UInt8]`,
    /// so these two are the production path; the generic overload above
    /// remains for streaming/test sequences.
    public mutating func parse<P: ParserPerformer>(
        _ bytes: [UInt8],
        performer: inout P
    ) {
        parse(bytes[...], performer: &performer)
    }

    /// A slice, so the reader feeds its batch in lock-sized pieces without
    /// copying each one into an `Array` of its own.
    ///
    /// Bounds-checked unaligned 16-byte loads classify printable runs. A
    /// scalar tail and every control-state byte still use `advance`; the
    /// borrowed pointer cannot escape `withUnsafeBytes`.
    public mutating func parse<P: ParserPerformer>(
        _ bytes: ArraySlice<UInt8>,
        performer: inout P
    ) {
        _ = parse(bytes, performer: &performer, stoppingAfterAPC: false)
    }

    /// As `parse(_:performer:)`, but with `stoppingAfterAPC` it returns
    /// right after an APC or OSC dispatch the performer answered with
    /// `requestsStopAfterAPC`. Returns how many bytes were consumed; the
    /// rest are the caller's to feed, and the parser's state carries over
    /// exactly as at any chunk boundary.
    public mutating func parse<P: ParserPerformer>(
        _ bytes: ArraySlice<UInt8>,
        performer: inout P,
        stoppingAfterAPC: Bool
    ) -> Int {
        // Set by any parse; only this one reads it, and only for its own bytes.
        if stoppingAfterAPC { dispatchedAPC = false }
        let span = bytes.span
        var offset = 0
        while offset < span.count {
            if case .ground = state {
                let byte = span[offset]
                if byte >= 0x20, byte < 0x7F {
                    offset = consumeASCIIRun(span, bytes, from: offset, performer: &performer)
                    continue
                }
                if byte >= 0x80, let end = Self.printUTF8Run(span, bytes, from: offset, performer: &performer) {
                    offset = end
                    continue
                }
                if byte == 0x1B, let next = consumeSimpleCSI(span, from: offset, performer: &performer) {
                    offset = next
                    if stopAfterDispatch(&offset, in: bytes, performer: &performer, stopping: stoppingAfterAPC) {
                        return offset
                    }
                    continue
                }
            }
            if state == .apcString || state == .apcIgnore {
                offset = consumeAPC(bytes, from: offset, performer: &performer)
            } else {
                advance(span[offset], performer: &performer)
                offset += 1
            }
            if stopAfterDispatch(&offset, in: bytes, performer: &performer, stopping: stoppingAfterAPC) {
                return offset
            }
        }
        return offset
    }

    @inline(__always)
    private func consumeASCIIRun<P: ParserPerformer>(
        _ span: Span<UInt8>, _ bytes: ArraySlice<UInt8>, from offset: Int, performer: inout P
    ) -> Int {
        // Short ANSI-separated runs do not amortize borrowing and
        // classifying a full vector. Keep their original span scan.
        var end = offset + 1
        let scalarLimit = min(span.count, offset + 16)
        while end < scalarLimit, span[end] >= 0x20, span[end] < 0x7F { end += 1 }
        if end == scalarLimit, end < span.count, span[end] >= 0x20, span[end] < 0x7F {
            end = Self.asciiRunEnd(bytes, from: end)
        }
        performer.printASCII(bytes[(bytes.startIndex + offset)..<(bytes.startIndex + end)])
        return end
    }

    /// Fast path for a complete CSI sequence in the current slice with no
    /// intermediates, colon sub-parameters, or embedded C0 controls. Returns
    /// the offset past the final byte, or nil leaving state in `.ground` so
    /// the byte-by-byte state machine handles anything unusual or split.
    @inline(__always)
    private mutating func consumeSimpleCSI<P: ParserPerformer>(
        _ span: Span<UInt8>, from offset: Int, performer: inout P
    ) -> Int? {
        guard offset + 2 < span.count, span[offset + 1] == 0x5B else { return nil }
        var cursor = offset + 2
        let marker = readCSIPrivateMarker(span, cursor: &cursor)
        guard cursor < span.count,
            let final = scanSimpleCSIParameters(span, cursor: &cursor)
        else {
            parameters.reset()
            return nil
        }
        performer.csiDispatch(
            CSISequence(
                parameters: parameters,
                intermediates: Intermediates(),
                privateMarker: marker,
                final: final
            )
        )
        if (marker == 0x3F && final == 0x6C) || (marker == 0 && final == 0x4A) {
            dispatchedAPC = true
        }
        parameters.reset()
        return cursor
    }

    @inline(__always)
    private func readCSIPrivateMarker(_ span: Span<UInt8>, cursor: inout Int) -> UInt8 {
        let lead = span[cursor]
        guard lead >= 0x3C, lead <= 0x3F else { return 0 }
        cursor += 1
        return lead
    }

    @inline(__always)
    private mutating func scanSimpleCSIParameters(_ span: Span<UInt8>, cursor: inout Int) -> UInt8? {
        let count = span.count
        var paramCount = 0
        var acc: UInt32 = 0
        var overflow = false
        while cursor < count {
            let byte = span[cursor]
            if byte >= 0x30, byte <= 0x39 {
                accumulateCSIDigit(byte, paramCount: &paramCount, acc: &acc, overflow: overflow)
            } else if byte == 0x3B {
                // Leave empty fields to the incremental path, which tracks
                // omissions separately from explicit zeroes.
                guard paramCount > 0, cursor + 1 < count, (0x30...0x39).contains(span[cursor + 1]) else { return nil }
                finishCSIParameter(paramCount: &paramCount, acc: &acc, overflow: &overflow)
            } else if byte >= 0x40, byte <= 0x7E {
                if !overflow, paramCount > 0 { parameters.setFastValue(UInt16(acc), at: paramCount - 1) }
                parameters.finalizeFast(count: paramCount, didOverflow: overflow)
                cursor += 1
                return byte
            } else {
                return nil
            }
            cursor += 1
        }
        return nil
    }

    @inline(__always)
    private func accumulateCSIDigit(_ byte: UInt8, paramCount: inout Int, acc: inout UInt32, overflow: Bool) {
        guard !overflow else { return }
        if paramCount == 0 { paramCount = 1 }
        let value = acc * 10 + UInt32(byte - 0x30)
        acc = value > UInt32(Parameters.maxValue) ? UInt32(Parameters.maxValue) : value
    }

    @inline(__always)
    private mutating func finishCSIParameter(paramCount: inout Int, acc: inout UInt32, overflow: inout Bool) {
        guard !overflow else { return }
        if paramCount == 0 { paramCount = 1 }
        parameters.setFastValue(UInt16(acc), at: paramCount - 1)
        if paramCount < Parameters.maxCount {
            paramCount += 1
            acc = 0
        } else {
            overflow = true
        }
    }

    /// After a byte that may have dispatched: stop once the performer asks,
    /// consuming the ST's `\` when it is the next byte. Returns whether the
    /// parse should return `offset`.
    private mutating func stopAfterDispatch<P: ParserPerformer>(
        _ offset: inout Int, in bytes: ArraySlice<UInt8>, performer: inout P, stopping: Bool
    ) -> Bool {
        guard stopping, dispatchedAPC else { return false }
        dispatchedAPC = false
        guard performer.requestsStopAfterAPC else { return false }
        // The ST's `\` too, when it is here: stopped in ground, a RIS fed in
        // the pause cannot strand it as text.
        if offset < bytes.count, bytes[bytes.startIndex + offset] == 0x5C, case .escape = state {
            advance(bytes[bytes.startIndex + offset], performer: &performer)
            offset += 1
        }
        return true
    }
}
