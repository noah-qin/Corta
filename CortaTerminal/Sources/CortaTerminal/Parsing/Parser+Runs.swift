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
            if case .ground = state, span[offset] >= 0x20, span[offset] < 0x7F {
                // Short ANSI-separated runs do not amortize borrowing and
                // classifying a full vector. Keep their original span scan.
                var end = offset + 1
                let scalarLimit = min(span.count, offset + 16)
                while end < scalarLimit, span[end] >= 0x20, span[end] < 0x7F { end += 1 }
                if end == scalarLimit, end < span.count, span[end] >= 0x20, span[end] < 0x7F {
                    end = Self.asciiRunEnd(bytes, from: end)
                }
                performer.printASCII(bytes[(bytes.startIndex + offset)..<(bytes.startIndex + end)])
                offset = end
            } else if case .ground = state, span[offset] >= 0x80,
                let end = Self.printUTF8Run(span, bytes, from: offset, performer: &performer)
            {
                // Never an APC dispatch to stop after: these only print.
                offset = end
            } else if state == .apcString || state == .apcIgnore {
                offset = consumeAPC(bytes, from: offset, performer: &performer)
                if stopAfterDispatch(&offset, in: bytes, performer: &performer, stopping: stoppingAfterAPC) {
                    return offset
                }
            } else {
                advance(span[offset], performer: &performer)
                offset += 1
                if stopAfterDispatch(&offset, in: bytes, performer: &performer, stopping: stoppingAfterAPC) {
                    return offset
                }
            }
        }
        return offset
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
