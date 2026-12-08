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

/// The VT500-series state machine, following Paul Williams' parser diagram
/// (<https://vt100.net/emu/dec_ansi_parser>).
///
/// It knows nothing about the screen. It consumes bytes, decodes UTF-8 in the
/// ground state, and tells a `ParserPerformer` what it recognised.
///
/// The caps in `SECURITY.md` §3 are part of the machine rather than a check
/// bolted on afterwards: parameter count and magnitude in `Parameters`,
/// intermediate count in `Intermediates`, and string length here. An
/// unterminated OSC — a stream that opens one and never closes it — must not
/// accumulate gigabytes, and a sequence that overflows is discarded and the
/// stream resynchronises rather than being half-applied.
public struct Parser: Sendable {
    /// The states of the diagram. Only XTGETTCAP and DECRQSS DCS strings
    /// are collected; every other device control string is consumed and ignored.
    public enum State: Sendable {
        case ground
        /// Ground, part-way through a UTF-8 sequence. A state of its own so
        /// the ASCII fast path, which runs only in `.ground`, cannot print
        /// past an open sequence without paying a check per run for it.
        case groundUTF8
        case escape
        case escapeIntermediate
        case csiEntry
        case csiParam
        case csiIntermediate
        case csiIgnore
        case oscString
        /// An OSC that exceeded `maxStringLength`; consumed to its terminator
        /// and never dispatched.
        case oscIgnore
        case dcsEntry
        case dcsParam
        case dcsIntermediate
        case dcsString
        case dcsEscape
        case dcsIgnore
        /// SOS and PM strings, consumed and dropped — nothing this project
        /// implements uses either.
        case sosPmString
        /// An APC string, collected for `apcDispatch`. Kitty graphics is the
        /// one user of APC.
        case apcString
        /// An APC string that exceeded `maxAPCStringLength`; consumed to its
        /// terminator and never dispatched.
        case apcIgnore
    }

    /// The hard limit on an OSC payload. Long enough for any real title, URL
    /// or clipboard payload; short enough that a hostile stream cannot use it
    /// as an allocator.
    public static let maxStringLength = 4096
    /// One legacy iTerm2 image plus a bounded metadata header. Multipart
    /// packets keep their smaller per-packet cap; both share the image cap.
    public static let maxInlineImageStringLength = KittyGraphics.maximumImageBytes / 3 * 4 + 4100

    /// The hard limit on one APC chunk. The Kitty graphics protocol chunks a
    /// transmission so that no single escape sequence has to be arbitrarily
    /// long. Its text asks for 4096-byte chunks, but kitty's own client —
    /// `kitten icat`, since kitty 0.31 — writes 128 KiB of base64 per chunk
    /// (`tools/tui/graphics/command.go`), and a cap sized to the text dropped
    /// every image it sent bigger than about 4 KB. So this is one of those
    /// chunks plus headroom for the `key=value,...;` control-data prefix,
    /// and still a hard, explicit cap (`SECURITY.md` §3): an unterminated APC
    /// string must not accumulate without bound any more than an
    /// unterminated OSC one may.
    public static let maxAPCStringLength = 128 * 1024 + 4096

    public private(set) var state: State = .ground

    private var parameters = Parameters()
    private var intermediates = Intermediates()
    private var privateMarker: UInt8 = 0
    private var stringBuffer: [UInt8] = []
    private var decoder = UTF8Decoder()
    /// An APC string was dispatched by the byte just advanced; read and
    /// cleared only by the stopping parse.
    private var dispatchedAPC = false
    private var oscStringLimit = Self.maxStringLength

    public init() {
        stringBuffer.reserveCapacity(256)
    }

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
            } else if case .apcString = state {
                offset = consumeAPC(bytes, from: offset, performer: &performer)
                if stopAfterDispatch(&offset, in: bytes, performer: &performer, stopping: stoppingAfterAPC) {
                    return offset
                }
            } else if case .apcIgnore = state {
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

    /// One run of an APC payload. Bytes at or above 0x20 are payload; CAN and
    /// SUB abort; ESC ends the string; any other C0 is dropped. Past
    /// `maxAPCStringLength` the whole string is discarded, same as appending
    /// up to the cap and then seeing one more payload byte.
    private mutating func consumeAPC<P: ParserPerformer>(
        _ bytes: ArraySlice<UInt8>, from start: Int, performer: inout P
    ) -> Int {
        var offset = start
        let count = bytes.count
        while offset < count {
            let index = bytes.startIndex + offset
            let byte = bytes[index]
            if byte == 0x18 || byte == 0x1A || byte == 0x1B {
                advance(byte, performer: &performer)
                return offset + 1
            }
            if byte < 0x20 {
                offset += 1
                continue
            }
            let end = bytes.withUnsafeBytes { raw -> Int in
                var end = offset + 1
                while end < raw.count, raw[end] >= 0x20 { end += 1 }
                return end
            }
            if case .apcString = state {
                let room = Self.maxAPCStringLength - stringBuffer.count
                if end - offset > room {
                    stringBuffer.removeAll(keepingCapacity: true)
                    state = .apcIgnore
                    offset = end
                    continue
                }
                stringBuffer.append(contentsOf: bytes[index..<(bytes.startIndex + end)])
            }
            offset = end
        }
        return offset
    }

    public mutating func advance<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        // "Anywhere" transitions, which outrank the current state. CAN and
        // SUB abort whatever is in progress; ESC restarts it. Without these a
        // malformed sequence would capture every byte after it. A UTF-8
        // sequence they cut short ends here too, as one U+FFFD: left open,
        // its lead byte joined the continuation bytes after the escape
        // sequence into a character nobody sent.
        switch byte {
        case 0x18, 0x1A:
            performer.oscDiscarded()
            stringBuffer.removeAll(keepingCapacity: stringBuffer.count <= Self.maxStringLength)
            if state == .groundUTF8 { endTruncatedSequence(performer: &performer) }
            state = .ground
            performer.execute(byte)
            return
        case 0x1B:
            if state == .dcsString { state = .dcsEscape; return }
            if state == .groundUTF8 { endTruncatedSequence(performer: &performer) }
            if state == .oscString { dispatchString(performer: &performer) }
            if state == .apcString { dispatchAPCString(performer: &performer) }
            clear()
            state = .escape
            return
        default:
            break
        }

        switch state {
        case .ground: ground(byte, performer: &performer)
        case .groundUTF8: groundUTF8(byte, performer: &performer)
        case .escape: escape(byte, performer: &performer)
        case .escapeIntermediate: escapeIntermediate(byte, performer: &performer)
        case .csiEntry: csiEntry(byte, performer: &performer)
        case .csiParam: csiParam(byte, performer: &performer)
        case .csiIntermediate: csiIntermediate(byte, performer: &performer)
        case .csiIgnore: csiIgnore(byte, performer: &performer)
        case .oscString: oscString(byte, performer: &performer)
        case .oscIgnore: oscIgnore(byte)
        case .dcsEntry, .dcsParam, .dcsIntermediate, .dcsIgnore:
            dcs(byte)
        case .dcsString: dcsString(byte)
        case .dcsEscape: dcsEscape(byte, performer: &performer)
        case .sosPmString:
            break  // Consumed until ESC, handled above.
        case .apcString: apcString(byte)
        case .apcIgnore:
            // An overflowed APC string's remaining bytes: discarded, same as
            // `oscIgnore`, until the "anywhere" ESC handling above ends it.
            break
        }
    }

}

// MARK: - States

extension Parser {

    private mutating func ground<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x00...0x1F:
            performer.execute(byte)
        case 0x20...0x7F:
            // Including DEL, as the diagram has it; the grid ignores DEL, as
            // xterm does, since it has no glyph to draw.
            performer.print(UInt32(byte))
        default:
            // 0x80 and above is UTF-8. A C1 control byte therefore arrives
            // as malformed UTF-8 and prints as U+FFFD, which is deliberate:
            // an invisible control byte is what makes an injection readable
            // as ordinary text (`SECURITY.md` §2.5).
            switch decoder.decode(byte) {
            case .incomplete:
                break
            case .scalar(let scalar):
                performer.print(scalar)
            case .invalid, .invalidThenIncomplete:
                performer.print(UTF8Decoder.replacement)
            case .invalidThen(let scalar):
                performer.print(UTF8Decoder.replacement)
                performer.print(scalar)
            }
            state = decoder.isPending ? .groundUTF8 : .ground
        }
    }

    /// Inside a UTF-8 sequence. A non-ASCII byte goes to the decoder, which
    /// judges it; an ASCII byte cannot continue a sequence (WHATWG), so the
    /// open one ends as U+FFFD and the byte is itself.
    private mutating func groundUTF8<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        if byte < 0x80 { endTruncatedSequence(performer: &performer) }
        ground(byte, performer: &performer)
    }

    private mutating func endTruncatedSequence<P: ParserPerformer>(performer: inout P) {
        _ = decoder.flush()
        performer.print(UTF8Decoder.replacement)
        state = .ground
    }

    private mutating func escape<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x20...0x2F:
            collectIntermediate(byte)
            if state == .escape { state = .escapeIntermediate }
        case 0x50:  // ESC P — DCS
            stringBuffer.removeAll(keepingCapacity: true)
            state = .dcsEntry
        case 0x58, 0x5E:  // ESC X / ESC ^ — SOS, PM: consumed and dropped.
            state = .sosPmString
        case 0x5F:  // ESC _ — APC (Kitty graphics)
            stringBuffer.removeAll(keepingCapacity: true)
            state = .apcString
        case 0x5B:  // ESC [ — CSI
            state = .csiEntry
        case 0x5D:  // ESC ] — OSC
            stringBuffer.removeAll(keepingCapacity: true)
            state = .oscString
            oscStringLimit = Self.maxStringLength
        case 0x7F:
            break  // DEL is ignored inside a sequence.
        default:
            performer.escapeDispatch(intermediates: intermediates, final: byte)
            if byte == 0x63 || (byte == 0x38 && intermediates.count == 1 && intermediates[0] == 0x23) {
                dispatchedAPC = true
            }
            state = .ground
        }
    }

    private mutating func escapeIntermediate<P: ParserPerformer>(
        _ byte: UInt8, performer: inout P
    ) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x20...0x2F:
            collectIntermediate(byte)
        case 0x7F:
            break
        default:
            performer.escapeDispatch(intermediates: intermediates, final: byte)
            if byte == 0x63 || (byte == 0x38 && intermediates.count == 1 && intermediates[0] == 0x23) {
                dispatchedAPC = true
            }
            state = .ground
        }
    }

    private mutating func csiEntry<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x20...0x2F:
            collectIntermediate(byte)
            if state == .csiEntry { state = .csiIntermediate }
        case 0x30...0x39:
            parameters.accumulate(byte - UInt8(ascii: "0"))
            state = .csiParam
        case 0x3B:
            parameters.separate()
            state = .csiParam
        case 0x3A:
            // A sub-parameter (`SGR 4:3`); only SGR reads them, and any other
            // sequence carrying one is dropped (`dispatchCSI`).
            parameters.separateSubparameter()
            state = .csiParam
        case 0x3C...0x3F:
            privateMarker = byte
            state = .csiParam
        case 0x7F:
            break
        default:
            dispatchCSI(final: byte, performer: &performer)
        }
    }

    private mutating func csiParam<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x30...0x39:
            parameters.accumulate(byte - UInt8(ascii: "0"))
        case 0x3B:
            parameters.separate()
        case 0x3A:
            parameters.separateSubparameter()
        case 0x20...0x2F:
            collectIntermediate(byte)
            if state == .csiParam { state = .csiIntermediate }
        case 0x3C...0x3F:
            state = .csiIgnore
        case 0x7F:
            break
        default:
            dispatchCSI(final: byte, performer: &performer)
        }
    }

    private mutating func csiIntermediate<P: ParserPerformer>(
        _ byte: UInt8, performer: inout P
    ) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x20...0x2F:
            collectIntermediate(byte)
        case 0x30...0x3F:
            state = .csiIgnore
        case 0x7F:
            break
        default:
            dispatchCSI(final: byte, performer: &performer)
        }
    }

    private mutating func csiIgnore<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x00...0x17, 0x19, 0x1C...0x1F:
            performer.execute(byte)
        case 0x40...0x7E:
            state = .ground
        default:
            break
        }
    }

    private mutating func oscString<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        switch byte {
        case 0x07:  // BEL, xterm's terminator.
            dispatchString(performer: &performer)
            state = .ground
        case 0x00...0x06, 0x08...0x1F:
            break  // Controls inside a string are dropped, not executed.
        default:
            if stringBuffer.count == 20 {
                if stringBuffer.starts(with: Array("1337;File=".utf8)) {
                    oscStringLimit = min(Self.maxInlineImageStringLength, performer.inlineImageStringLimit())
                } else if stringBuffer.starts(with: Array("1337;FilePart=".utf8)) {
                    oscStringLimit = 1024 * 1024
                } else if stringBuffer.starts(with: Array("5522;type=wdata".utf8)) {
                    oscStringLimit = 8192
                }
            }
            guard stringBuffer.count < oscStringLimit else {
                performer.oscDiscarded()
                // Discard the whole sequence rather than a truncated one: a
                // half-applied title or clipboard payload is worse than none.
                stringBuffer.removeAll(keepingCapacity: false)
                state = .oscIgnore
                return
            }
            stringBuffer.append(byte)
        }
    }

    private mutating func oscIgnore(_ byte: UInt8) {
        if byte == 0x07 { state = .ground }
    }

    /// Collects an APC string's payload — see `maxAPCStringLength`'s doc
    /// comment for the cap. APC's only terminator is ST (`ESC \`), unlike
    /// OSC's BEL-or-ST, so unlike `oscString` there is no in-state
    /// terminator byte to watch for here: ESC always outranks this state
    /// (the "anywhere" handling in `advance`), which dispatches and clears
    /// before this is ever reached again.
    private mutating func apcString(_ byte: UInt8) {
        switch byte {
        case 0x00...0x1F:
            break  // Controls inside a string are dropped, not executed.
        default:
            guard stringBuffer.count < Self.maxAPCStringLength else {
                // Discard the whole sequence rather than a truncated one —
                // same reasoning as `oscString`'s overflow: a half-decoded
                // image is worse than none.
                stringBuffer.removeAll(keepingCapacity: true)
                state = .apcIgnore
                return
            }
            stringBuffer.append(byte)
        }
    }

    /// A DECRQSS/XTGETTCAP body: printable bytes up to the cap, past which
    /// the rest is ignored.
    @inline(__always)
    private mutating func dcsString(_ byte: UInt8) {
        guard byte >= 0x20, byte != 0x7F else { return }
        if stringBuffer.count < Self.maxStringLength {
            stringBuffer.append(byte)
        } else {
            stringBuffer.removeAll(keepingCapacity: true); state = .dcsIgnore
        }
    }

    /// ESC inside a DCS body: `\` completes ST and dispatches it; anything
    /// else starts a new escape sequence and abandons the string.
    @inline(__always)
    private mutating func dcsEscape<P: ParserPerformer>(_ byte: UInt8, performer: inout P) {
        if byte == 0x5C {
            performer.dcsDispatch(stringBuffer[...]); state = .ground
        } else {
            state = .escape; escape(byte, performer: &performer)
        }
        stringBuffer.removeAll(keepingCapacity: true)
    }

    /// Only the exact XTGETTCAP/DECRQSS introducers are collected. Other DCSs are dropped.
    private mutating func dcs(_ byte: UInt8) {
        if byte < 0x20 || byte == 0x7F { return }
        if state == .dcsEntry, byte == 0x2B || byte == 0x24 {
            stringBuffer = [byte]
            state = .dcsIntermediate
        } else if state == .dcsIntermediate, stringBuffer == [0x2B] || stringBuffer == [0x24], byte == 0x71 {
            stringBuffer.append(byte)
            state = .dcsString
        } else {
            stringBuffer.removeAll(keepingCapacity: true)
            state = .dcsIgnore
        }
    }

    // MARK: - Helpers

    private mutating func collectIntermediate(_ byte: UInt8) {
        guard intermediates.collect(byte) else {
            // More intermediates than any real sequence has. Consume the
            // rest of it rather than printing its final byte as text.
            state = .csiIgnore
            return
        }
    }

    private mutating func dispatchCSI<P: ParserPerformer>(final: UInt8, performer: inout P) {
        // Sub-parameters mean something only to plain SGR here. Anywhere else
        // the whole sequence is ignored, as every colon once was: reading
        // `CSI 1:2 H` as a cursor position would be a guess.
        let isSGR = final == UInt8(ascii: "m") && privateMarker == 0 && intermediates.count == 0
        guard !parameters.hasSubparameters || isSGR else {
            state = .ground
            clear()
            return
        }
        performer.csiDispatch(
            CSISequence(
                parameters: parameters,
                intermediates: intermediates,
                privateMarker: privateMarker,
                final: final
            )
        )
        // DECRST can reflow the parked screen and ED can erase the display.
        if (privateMarker == 0x3F && final == 0x6C) || (privateMarker == 0 && final == 0x4A) {
            dispatchedAPC = true
        }
        state = .ground
        clear()
    }

    private mutating func dispatchString<P: ParserPerformer>(performer: inout P) {
        performer.oscDispatch(stringBuffer[...])
        dispatchedAPC = true
        stringBuffer.removeAll(keepingCapacity: stringBuffer.count <= Self.maxStringLength)
    }

    private mutating func dispatchAPCString<P: ParserPerformer>(performer: inout P) {
        performer.apcDispatch(stringBuffer[...])
        stringBuffer.removeAll(keepingCapacity: true)
        dispatchedAPC = true
    }

    private mutating func clear() {
        parameters.reset()
        intermediates.reset()
        privateMarker = 0
    }
}
