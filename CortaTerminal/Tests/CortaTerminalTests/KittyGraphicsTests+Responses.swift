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

import Foundation
import Testing

@testable import CortaTerminal

extension KittyGraphicsTests {
    // MARK: - Responses (`a=q` and the OK/error acknowledgment)

    /// A real client verification pass against `kitten icat` found this
    /// implementation never answered anything: `icat` sends `a=q` before
    /// ever transmitting a real image and refuses outright when nothing
    /// answers it (`KittyGraphics.swift`'s doc comment).
    @Test("a=q answers OK for a plausible header without storing or displaying anything")
    func queryAnswersOKWithoutStoringAnything() {
        var terminal = Terminal(rows: 10, columns: 40)
        terminal.feed(Self.apc("a=q,i=1,f=32,s=2,v=2"))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=1;OK\u{1B}\\".utf8))
        #expect(terminal.grid.imagePlacements.imageCount == 0)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("a=q for a PNG header with no declared size still answers OK")
    func queryAnswersOKForPNGWithNoDeclaredSize() {
        var terminal = Terminal(rows: 10, columns: 40)
        terminal.feed(Self.apc("a=q,i=2,f=100"))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=2;OK\u{1B}\\".utf8))
    }

    @Test("a=q for a zero-sized raw header answers an error")
    func queryAnswersAnErrorForAZeroSizedRawHeader() {
        var terminal = Terminal(rows: 10, columns: 40)
        terminal.feed(Self.apc("a=q,i=3,f=32"))  // f=32 (RGBA) with no s=/v=.
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=3;EINVAL:bad dimensions\u{1B}\\".utf8))
    }

    @Test("a successful transmit-and-display answers once, for the transmit, not twice")
    func successfulTransmitAndDisplayAnswersOnce() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=11,f=32,s=1,v=1", payload: payload))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=11;OK\u{1B}\\".utf8))
    }

    @Test("a malformed payload answers an error instead of silence")
    func malformedPayloadAnswersAnError() {
        var terminal = Terminal(rows: 10, columns: 40)
        // Declares 4x4 (64 bytes) but sends only a 1x1 (4-byte) payload —
        // the same shape `mismatchedByteCountIsDropped` above covers, now
        // asserting the response side of the same failure.
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=12,f=32,s=4,v=4", payload: payload))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=12;EINVAL:bad size\u{1B}\\".utf8))
    }

    /// The per-chunk budget guard in `receiveChunk` must answer, not drop
    /// the pending transmission silently: `respond`'s own doc comment says
    /// every non-quiet command is acknowledged, and a real client would be
    /// left waiting on an OK/error that never comes.
    @Test("a chunked transmission that overflows the byte budget still answers, not silence")
    func oversizedChunkedTransmissionStillAnswers() {
        var terminal = Terminal(rows: 10, columns: 40)
        let budget = KittyGraphics.maximumImageBytes / 3 * 4 + 4
        // Each wire chunk is itself capped at Parser.maxAPCStringLength, so
        // crossing the accumulator's ~85 MB budget takes many legitimate-
        // sized chunks, not one large one — chosen well under that cap to
        // leave room for the control-data prefix.
        let chunkPayload = String(repeating: "A", count: 6000)
        let continuationChunk = Self.apc("i=15,m=1", payload: chunkPayload)

        var stream = Self.apc("a=T,i=15,f=32,s=2,v=2,m=1", payload: chunkPayload)
        var accumulated = chunkPayload.utf8.count
        // Stop as soon as one more chunk would cross the budget, then send
        // exactly that one chunk — the stream ends there, so the response
        // it triggers is the only one in the output.
        while accumulated + chunkPayload.utf8.count <= budget {
            stream += continuationChunk
            accumulated += chunkPayload.utf8.count
        }
        stream += continuationChunk

        terminal.feed(stream)
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=15;EINVAL:too large\u{1B}\\".utf8))
        #expect(terminal.grid.imagePlacements.imageCount == 0)
    }

    @Test("a bare a=p answers with both the image and placement ids")
    func bareDisplayAnswersWithImageAndPlacementIDs() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=13,f=32,s=1,v=1", payload: payload))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=13;OK\u{1B}\\".utf8), "the bare transmit (a=t) responds too")

        terminal.feed(Self.apc("a=p,i=13,p=7"))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=13,p=7;OK\u{1B}\\".utf8))
    }

    @Test("q=1 suppresses the OK response but not an error")
    func quiet1SuppressesOKButNotError() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=14,f=32,s=1,v=1,q=1", payload: payload))
        #expect(terminal.takeOutput().isEmpty)

        let badPayload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=15,f=32,s=4,v=4,q=1", payload: badPayload))
        #expect(!terminal.takeOutput().isEmpty, "an error still answers under q=1")
    }

    @Test("q=2 suppresses every response, success or error")
    func quiet2SuppressesEveryResponse() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=16,f=32,s=1,v=1,q=2", payload: payload))
        #expect(terminal.takeOutput().isEmpty)

        let badPayload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=17,f=32,s=4,v=4,q=2", payload: badPayload))
        #expect(terminal.takeOutput().isEmpty, "an error is suppressed too under q=2")
    }

    @Test("a chunked transmission answers once, after the final chunk, using the first chunk's q=")
    func chunkedTransmissionAnswersOnceAfterTheFinalChunk() {
        var terminal = Terminal(rows: 10, columns: 40)
        let whole = Self.rgba(4).base64EncodedString()
        let midpoint = whole.index(whole.startIndex, offsetBy: whole.count / 2)
        let firstHalf = String(whole[whole.startIndex..<midpoint])
        let secondHalf = String(whole[midpoint...])

        terminal.feed(Self.apc("a=T,i=18,f=32,s=2,v=2,m=1", payload: firstHalf))
        #expect(terminal.takeOutput().isEmpty, "no response before the transmission finishes")

        terminal.feed(Self.apc("i=18,m=0", payload: secondHalf))
        #expect(terminal.takeOutput() == Array("\u{1B}_Gi=18;OK\u{1B}\\".utf8))
    }

    @Test("running out of tracked placements answers ENOSPC")
    func runningOutOfPlacementsAnswersENOSPC() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=19,f=32,s=1,v=1,q=2", payload: payload))

        for placementID in 1...KittyGraphics.maximumTrackedPlacements {
            terminal.feed(Self.apc("a=p,i=19,p=\(placementID),q=2"))
        }
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == KittyGraphics.maximumTrackedPlacements)

        terminal.feed(
            Self.apc("a=p,i=19,p=\(KittyGraphics.maximumTrackedPlacements + 1)")
        )
        let response = String(decoding: terminal.takeOutput(), as: UTF8.self)
        #expect(response.contains("ENOSPC"))
    }

    // MARK: - Invalid ids

    /// Three release-build SIGTRAP reproducers, plus the boundary
    /// values on each side: every id on the wire is unsigned 32-bit, and a
    /// negative or overflowing one must be ignored like any unrecognised
    /// sequence (`KittyGraphicsParser.uint32ID`) — never trapped on, never
    /// clamped into a *different* id.

    @Test("a=p with a negative image id is ignored, not a trap")
    func bareDisplayWithNegativeImageIDIsIgnored() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=1,f=32,s=1,v=1,q=2", payload: payload))

        terminal.feed(Self.apc("a=p,i=-1"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
        #expect(terminal.grid.imagePlacements.imageCount == 1)
    }

    @Test("a=p with an overflowing placement id is ignored, not a trap")
    func bareDisplayWithOverflowingPlacementIDIsIgnored() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=1,f=32,s=1,v=1,q=2", payload: payload))

        terminal.feed(Self.apc("a=p,i=1,p=4294967296"))  // UInt32.max + 1
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)

        // The boundary value itself is legal and must still place.
        terminal.feed(Self.apc("a=p,i=1,p=4294967295"))  // UInt32.max
        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.count == 1)
        #expect(placements.first?.id == KittyGraphics.PlacementID(rawValue: UInt32.max))
    }

    @Test("a=d with a negative image id deletes nothing, not a trap")
    func deleteWithNegativeImageIDDeletesNothing() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=5,f=32,s=1,v=1,q=2", payload: payload))

        terminal.feed(Self.apc("a=d,d=i,i=-1"))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    @Test("a transmit-and-display with an overflowing image id is ignored, not a trap")
    func transmitWithOverflowingImageIDIsIgnored() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=4294967296,f=32,s=1,v=1", payload: payload))  // UInt32.max + 1
        #expect(terminal.grid.imagePlacements.imageCount == 0)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)

        // The boundary value itself is legal and must still transmit.
        terminal.feed(Self.apc("a=T,i=4294967295,f=32,s=1,v=1", payload: payload))  // UInt32.max
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    @Test("a=T with a present-but-invalid p= drops the whole command, transmit included")
    func transmitAndDisplayWithInvalidPlacementIDDropsTheWholeCommand() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1,p=4294967296", payload: payload))
        #expect(terminal.grid.imagePlacements.imageCount == 0, "storing the image would leave an unplaceable orphan")
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("a delete whose p= is not a valid id deletes nothing rather than widening to the whole image")
    func deleteWithInvalidPlacementIDDeletesNothing() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=6,f=32,s=1,v=1,q=2", payload: payload))
        terminal.feed(Self.apc("a=p,i=6,p=1,q=2"))
        terminal.feed(Self.apc("a=p,i=6,p=2,q=2"))

        terminal.feed(Self.apc("a=d,d=i,i=6,p=4294967296"))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 2)
    }

    @Test("placementList orders z-index ascending, equal z in transmission order")
    func placementListSortsByZThenTransmission() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=1,f=32,s=1,v=1,q=2", payload: payload))
        terminal.feed(Self.apc("a=t,i=2,f=32,s=1,v=1,q=2", payload: payload))
        // Transmission order: (i=1,p=1,z=5), (i=2,p=1,z=0), (i=1,p=2,z=0).
        terminal.feed(Self.apc("a=p,i=1,p=1,z=5,q=2"))
        terminal.feed(Self.apc("a=p,i=2,p=1,z=0,q=2"))
        terminal.feed(Self.apc("a=p,i=1,p=2,z=0,q=2"))

        let transmission = terminal.grid.imagePlacements.orderedPlacements()
        #expect(transmission.map(\.zIndex) == [5, 0, 0], "the baseline keeps transmission order")

        let ordered = terminal.grid.imagePlacements.placementList()
        #expect(ordered.map(\.imageID.rawValue) == [2, 1, 1])
        #expect(ordered.map(\.id.rawValue) == [1, 2, 1])
        #expect(ordered.map(\.zIndex) == [0, 0, 5])
    }

    @Test("imageBytes returns the bytes the client sent, and nil for an unknown id")
    func imageBytesReturnsStoredPayload() {
        var terminal = Terminal(rows: 10, columns: 40)
        let pixels = Self.rgba(1)
        terminal.feed(Self.apc("a=t,i=7,f=32,s=1,v=1,q=2", payload: pixels.base64EncodedString()))

        let id = KittyGraphics.ImageID(rawValue: 7)
        #expect(terminal.grid.imagePlacements.imageBytes(for: id) == Array(pixels))
        #expect(terminal.grid.imagePlacements.imageBytes(
            for: KittyGraphics.ImageID(rawValue: 8)) == nil)
    }

    /// The first chunk of a sized image must append into the buffer reserved
    /// for the whole frame. Replacing that buffer with the chunk drops the
    /// capacity and later chunks reallocate.
    @Test func firstChunkKeepsTheReservedBase64Capacity() throws {
        var performer = Performer(grid: Grid(rows: 2, columns: 2))
        var parser = Parser()
        let width = 1920
        let height = 1080
        let reserved = width * height * 4 / 3 * 4 + 4
        let chunk = "AAAA"
        let bytes = Array("\u{1b}_Ga=t,f=32,s=\(width),v=\(height),m=1;\(chunk)\u{1b}\\".utf8)
        parser.parse(bytes, performer: &performer)
        let pending = try #require(performer.state.pendingImageTransmission)
        #expect(pending.base64 == Array(chunk.utf8))
        #expect(pending.base64.capacity >= reserved)
    }
}
