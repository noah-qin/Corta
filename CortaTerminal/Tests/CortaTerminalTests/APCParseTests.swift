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

import Testing

@testable import CortaTerminal

/// APC payloads are collected in runs. These compare that path with one
/// `advance` per byte: ST, CAN, SUB, dropped C0, split chunks and a payload
/// past `maxAPCStringLength`.
@Suite("APC bulk parse")
struct APCParseTests {
    private struct Recorder: ParserPerformer {
        enum Event: Equatable {
            case print(UInt32)
            case execute(UInt8)
            case escape(UInt8)
            case apc([UInt8])
        }
        var events: [Event] = []
        var requestsStopAfterAPC = false
        mutating func print(_ scalar: UInt32) { events.append(.print(scalar)) }
        mutating func execute(_ byte: UInt8) { events.append(.execute(byte)) }
        mutating func escapeDispatch(intermediates: Intermediates, final: UInt8) {
            events.append(.escape(final))
        }
        mutating func apcDispatch(_ bytes: ArraySlice<UInt8>) { events.append(.apc(Array(bytes))) }
    }

    private func bulk(_ bytes: [UInt8], chunk: Int) -> (Recorder, Parser.State) {
        var parser = Parser()
        var performer = Recorder()
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + max(chunk, 1))
            let consumed = parser.parse(bytes[offset..<end], performer: &performer, stoppingAfterAPC: false)
            if consumed == 0 { break }
            offset += consumed
        }
        return (performer, parser.state)
    }

    /// One `advance` per byte: the state machine, with no run fast path.
    private func byByte(_ bytes: [UInt8]) -> (Recorder, Parser.State) {
        var parser = Parser()
        var performer = Recorder()
        for byte in bytes { parser.advance(byte, performer: &performer) }
        return (performer, parser.state)
    }

    /// Every chunk size, including one byte, against `advance`.
    private func matchesReference(_ bytes: [UInt8]) {
        let reference = byByte(bytes)
        for chunk in [1, 2, 3, 7, 64, 4096, max(bytes.count, 1)] {
            let parsed = bulk(bytes, chunk: chunk)
            #expect(parsed.0.events == reference.0.events, "chunk \(chunk)")
            #expect(String(describing: parsed.1) == String(describing: reference.1), "chunk \(chunk)")
        }
    }

    @Test("a payload run matches byte-at-a-time APC collection")
    func payloadRunMatchesAdvance() {
        var bytes = Array("\u{1B}_Ghello".utf8)
        bytes.append(0x7F)
        bytes.append(contentsOf: Array(" world".utf8))
        bytes.append(0x01) // dropped, not executed
        bytes.append(contentsOf: Array("!\u{1B}\\Z".utf8))
        matchesReference(bytes)
        let events = bulk(bytes, chunk: 4096).0.events
        #expect(events.contains(.apc(Array("Ghello\u{7F} world!".utf8))))
        #expect(events.contains(.print(UInt32(UInt8(ascii: "Z")))))
        #expect(!events.contains(.execute(0x01)))
    }

    @Test("CAN and SUB abort an APC and are executed")
    func cancelAndSubstituteAbort() {
        matchesReference(Array("\u{1B}_Gabc\u{18}Z".utf8))
        matchesReference(Array("\u{1B}_Gabc\u{1A}Z".utf8))
        let cancelled = bulk(Array("\u{1B}_Gabc\u{18}Z".utf8), chunk: 64).0.events
        #expect(!cancelled.contains { if case .apc = $0 { true } else { false } })
        #expect(cancelled.contains(.execute(0x18)))
        #expect(cancelled.contains(.print(UInt32(UInt8(ascii: "Z")))))
    }

    @Test("ESC inside an APC dispatches it and starts the next sequence")
    func escapeDispatchesAndRestarts() {
        let bytes = Array("\u{1B}_Ghi\u{1B}[2J".utf8)
        matchesReference(bytes)
        let events = bulk(bytes, chunk: 5).0.events
        #expect(events.first == .apc(Array("Ghi".utf8)))
    }

    @Test("a payload split across chunks is one string")
    func splitChunksAreOneString() {
        let bytes = Array("\u{1B}_".utf8) + Array(repeating: UInt8(ascii: "A"), count: 50_000)
            + Array("\u{1B}\\".utf8)
        matchesReference(bytes)
        let events = bulk(bytes, chunk: 1000).0.events
        #expect(events == [.apc(Array(repeating: UInt8(ascii: "A"), count: 50_000)), .escape(0x5C)])
    }

    @Test("a payload past the cap is discarded whole, including across chunks")
    func overLengthPayloadIsDiscarded() {
        let within = Array("\u{1B}_".utf8) + Array(repeating: UInt8(ascii: "B"), count: Parser.maxAPCStringLength)
            + Array("\u{1B}\\Z".utf8)
        matchesReference(within)
        #expect(bulk(within, chunk: 4096).0.events.contains(.apc(
            Array(repeating: UInt8(ascii: "B"), count: Parser.maxAPCStringLength))))

        let over = Array("\u{1B}_".utf8)
            + Array(repeating: UInt8(ascii: "B"), count: Parser.maxAPCStringLength + 64)
            + Array("\u{1B}\\Z".utf8)
        matchesReference(over)
        let events = bulk(over, chunk: 10_000).0.events
        #expect(!events.contains { if case .apc = $0 { true } else { false } })
        #expect(events.contains(.print(UInt32(UInt8(ascii: "Z")))))
    }

    @Test("stopping after an APC still consumes the string terminator")
    func stopAfterAPCConsumesTerminator() {
        let bytes = Array("\u{1B}_Gok\u{1B}\\NEXT".utf8)
        var parser = Parser()
        var performer = Recorder()
        performer.requestsStopAfterAPC = true
        let consumed = parser.parse(bytes[...], performer: &performer, stoppingAfterAPC: true)
        #expect(consumed == bytes.count - 4)
        // `\` is the ST's second byte and an escape final, same as any other ST.
        #expect(performer.events == [.apc(Array("Gok".utf8)), .escape(0x5C)])
        #expect(parser.state == .ground)

        // The same request, fed in pieces that split the payload but keep
        // the terminator and the following text in the call that finishes it.
        var chunked = Parser()
        var chunkedPerformer = Recorder()
        chunkedPerformer.requestsStopAfterAPC = true
        let prefix = Array("\u{1B}_Go".utf8)
        _ = chunked.parse(prefix[...], performer: &chunkedPerformer, stoppingAfterAPC: true)
        let rest = Array("k\u{1B}\\NEXT".utf8)
        let restConsumed = chunked.parse(rest[...], performer: &chunkedPerformer, stoppingAfterAPC: true)
        #expect(restConsumed == rest.count - 4)
        #expect(chunkedPerformer.events == [.apc(Array("Gok".utf8)), .escape(0x5C)])
        #expect(chunked.state == .ground)
    }
}
