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

/// The Kitty graphics protocol subset `KittyGraphics.swift` documents:
/// direct (base64, in-band) transmission, placement and deletion. Driven
/// directly against `Terminal.feed`, the same way `HyperlinkTests` and
/// `OSCTests` exercise their protocols — real APC byte sequences in, the
/// core's resulting state out.
@Suite("Kitty graphics")
struct KittyGraphicsTests {
    /// One APC sequence: `ESC _ G <control>;<payload> ESC \`.
    static func apc(_ control: String, payload: String = "") -> [UInt8] {
        Array("\u{1B}_G\(control);\(payload)\u{1B}\\".utf8)
    }

    static func rgba(_ pixels: Int) -> Data {
        Data(repeating: 0xFF, count: pixels * 4)
    }

    @Test("a single-chunk RGBA transmit-and-display places an image at the cursor")
    func transmitAndDisplayPlacesAtCursor() {
        var terminal = Terminal(rows: 10, columns: 40)
        terminal.feed(Array("\u{1B}[3;4H".utf8))  // CUP, 1-indexed: row 2, column 3 (0-indexed)
        let payload = Self.rgba(4).base64EncodedString()  // 2x2 RGBA
        terminal.feed(Self.apc("a=T,i=1,f=32,s=2,v=2", payload: payload))

        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.count == 1)
        #expect(placements.first?.row == 2)
        #expect(placements.first?.column == 3)
        #expect(placements.first?.imageID == KittyGraphics.ImageID(rawValue: 1))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
    }

    @Test("a malformed RGBA payload (wrong byte count for its declared size) is dropped, not clamped")
    func mismatchedByteCountIsDropped() {
        var terminal = Terminal(rows: 10, columns: 40)
        // Declares 4x4 (64 bytes) but sends only a 1x1 (4-byte) payload.
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=4,v=4", payload: payload))
        #expect(terminal.grid.imagePlacements.imageCount == 0)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("a chunked transmission is only decoded once the final chunk arrives")
    func chunkedTransmissionWaitsForTheFinalChunk() {
        var terminal = Terminal(rows: 10, columns: 40)
        let whole = Self.rgba(4).base64EncodedString()  // 2x2 RGBA, 12 base64 chars
        let midpoint = whole.index(whole.startIndex, offsetBy: whole.count / 2)
        let firstHalf = String(whole[whole.startIndex..<midpoint])
        let secondHalf = String(whole[midpoint...])

        terminal.feed(Self.apc("a=T,i=7,f=32,s=2,v=2,m=1", payload: firstHalf))
        #expect(terminal.grid.imagePlacements.imageCount == 0, "must not decode before the last chunk")

        terminal.feed(Self.apc("i=7,m=0", payload: secondHalf))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    /// The protocol's own form: "subsequent chunks must have only the m and
    /// optionally q keys". Read as image 0, the first chunk was discarded and
    /// the client was told `EINVAL:bad size` — every chunked image from a
    /// client that numbers its images.
    @Test("a continuation chunk with only m= continues the open transmission")
    func continuationWithoutImageID() {
        var terminal = Terminal(rows: 10, columns: 40)
        let whole = Self.rgba(4).base64EncodedString()
        let midpoint = whole.index(whole.startIndex, offsetBy: whole.count / 2)
        terminal.feed(Self.apc("a=T,i=7,f=32,s=2,v=2,m=1", payload: String(whole[..<midpoint])))
        terminal.feed(Self.apc("q=0,m=1", payload: ""))
        terminal.feed(Self.apc("m=0", payload: String(whole[midpoint...])))
        #expect(terminal.grid.imagePlacements.image(KittyGraphics.ImageID(rawValue: 7)) != nil)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
        #expect(String(decoding: terminal.takeOutput(), as: UTF8.self) == "\u{1B}_Gi=7;OK\u{1B}\\")
    }

    @Test("a chunk naming another image still abandons the open transmission")
    func newImageIDAbandonsTransmission() {
        var terminal = Terminal(rows: 10, columns: 40)
        let whole = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=7,f=32,s=2,v=2,m=1", payload: "AAAA"))
        terminal.feed(Self.apc("a=T,i=8,f=32,s=1,v=1", payload: whole))
        #expect(terminal.grid.imagePlacements.image(KittyGraphics.ImageID(rawValue: 8)) != nil)
        #expect(terminal.grid.imagePlacements.image(KittyGraphics.ImageID(rawValue: 7)) == nil)
    }

    @Test("transmit without display (a=t) stores the image but places nothing")
    func transmitOnlyStoresWithoutPlacing() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=9,f=32,s=1,v=1", payload: payload))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("a=p places an already-transmitted image without re-sending its bytes")
    func bareDisplayPlacesAPreviouslyTransmittedImage() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=3,f=32,s=1,v=1", payload: payload))
        terminal.feed(Array("\u{1B}[6;6H".utf8))  // CUP, 1-indexed: row 5, column 5 (0-indexed)
        terminal.feed(Self.apc("a=p,i=3"))

        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.count == 1)
        #expect(placements.first?.row == 5)
        #expect(placements.first?.column == 5)
    }

    /// Real `kitten icat` sends exactly this shape for a plain (non-`--place`,
    /// non-reused) display — `a=T,q=2,f=100,s=64,v=64;<payload>`, no `i=` at
    /// all — captured from an actual `--transfer-mode=stream` run against a
    /// Release build. Requiring a positive id would silently drop the whole
    /// command.
    @Test("a transmit-and-display with no i= at all (a real client's common shape) still places")
    func transmitAndDisplayWithNoImageIDStillPlaces() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,q=2,f=32,s=1,v=1", payload: payload))
        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.count == 1)
        #expect(placements.first?.imageID != KittyGraphics.ImageID(rawValue: 0), "an id of its own")
        #expect(terminal.grid.imagePlacements.imageCount == 1)
    }

    /// kitty keeps every id-less image; under one shared id 0, each `icat`
    /// replaced the last and took the earlier picture off the screen.
    @Test("each image sent with no i= is kept, and stays placed, beside the others")
    func idlessImagesDoNotReplaceEachOther() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,q=2,f=32,s=1,v=1", payload: payload))
        terminal.feed(Array("\r\n".utf8))
        terminal.feed(Self.apc("a=T,q=2,f=32,s=1,v=1", payload: payload))
        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.map(\.row) == [0, 1])
        #expect(Set(placements.map(\.imageID)).count == 2)
        #expect(terminal.grid.imagePlacements.imageCount == 2)
    }

    @Test("past the image cap, the oldest id-less image gives way rather than the new one being refused")
    func idlessImagesEvictOldestAtTheCap() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        for _ in 0..<(KittyGraphics.maximumTrackedImages + 5) {
            terminal.feed(Self.apc("a=T,f=32,s=1,v=1", payload: payload))
            #expect(terminal.takeOutput() == Array("\u{1B}_Gi=0;OK\u{1B}\\".utf8))
        }
        #expect(terminal.grid.imagePlacements.imageCount == KittyGraphics.maximumTrackedImages)
        #expect(terminal.grid.imagePlacements.placementCount == KittyGraphics.maximumTrackedImages)
    }

    @Test("a=p for an image that was never transmitted places nothing")
    func bareDisplayOfAnUnknownImageDoesNothing() {
        var terminal = Terminal(rows: 10, columns: 40)
        terminal.feed(Self.apc("a=p,i=42"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("deleting by image id removes every placement of that image and the image itself")
    func deleteByImageRemovesItsPlacements() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=5,f=32,s=1,v=1", payload: payload))
        terminal.feed(Self.apc("a=p,i=5,p=1"))
        terminal.feed(Self.apc("a=p,i=5,p=2"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 2)

        terminal.feed(Self.apc("a=d,d=i,i=5"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
        #expect(terminal.grid.imagePlacements.imageCount == 0)
    }

    @Test("deleting a specific placement leaves the image and its other placements")
    func deleteByPlacementLeavesTheImageAndOtherPlacements() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=t,i=6,f=32,s=1,v=1", payload: payload))
        terminal.feed(Self.apc("a=p,i=6,p=1"))
        terminal.feed(Self.apc("a=p,i=6,p=2"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 2)

        terminal.feed(Self.apc("a=d,d=i,i=6,p=1"))
        let remaining = terminal.grid.imagePlacements.orderedPlacements()
        #expect(remaining.count == 1)
        #expect(remaining.first?.id == KittyGraphics.PlacementID(rawValue: 2))
        #expect(terminal.grid.imagePlacements.imageCount == 1)
    }

    @Test("a=d,d=a deletes everything")
    func deleteAllClearsEverything() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1", payload: payload))
        terminal.feed(Self.apc("a=T,i=2,f=32,s=1,v=1", payload: payload))
        #expect(terminal.grid.imagePlacements.imageCount == 2)

        terminal.feed(Self.apc("a=d"))  // `d=` absent defaults to "a".
        #expect(terminal.grid.imagePlacements.imageCount == 0)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)
    }

    @Test("an unrecognised delete target (by-position) deletes nothing")
    func unrecognisedDeleteTargetDeletesNothing() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1", payload: payload))
        terminal.feed(Self.apc("a=d,d=p,x=1,y=1"))  // by-position: not implemented.
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    @Test("a column resize (reflow) drops every placement but not the transmitted image")
    func columnResizeDropsPlacementsNotImages() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1", payload: payload))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)

        terminal.grid.resize(rows: 10, columns: 30)
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty, "a column change must drop placements")
        #expect(terminal.grid.imagePlacements.imageCount == 1, "the transmitted image itself must survive")

        // A bare re-placement (no re-transmission) works after the resize.
        terminal.feed(Self.apc("a=p,i=1"))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    @Test("a row-only resize keeps placements")
    func rowOnlyResizeKeepsPlacements() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1", payload: payload))
        terminal.grid.resize(rows: 20, columns: 40)
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }

    @Test("entering the alternate screen clears placements; exiting restores the main screen's")
    func alternateScreenParksAndRestoresPlacements() {
        var terminal = Terminal(rows: 10, columns: 40)
        let payload = Self.rgba(1).base64EncodedString()
        terminal.feed(Self.apc("a=T,i=1,f=32,s=1,v=1", payload: payload))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)

        terminal.feed(Array("\u{1B}[?1049h".utf8))
        #expect(terminal.grid.imagePlacements.orderedPlacements().isEmpty)

        terminal.feed(Array("\u{1B}[?1049l".utf8))
        #expect(terminal.grid.imagePlacements.orderedPlacements().count == 1)
    }
}

extension KittyGraphicsTests {
    @Test("a declared size with no matching payload is rejected rather than allocated for")
    func declaredSizeWithoutAMatchingPayloadIsRejected() {
        var terminal = Terminal(rows: 10, columns: 40)
        // `s=`/`v=` are clamped to 8192 by the parser regardless of what a
        // stream asks for, and the *declared* width/height then has to
        // match the *actual* decoded byte count exactly — a huge claimed
        // size backed by a handful of real bytes is refused at that check,
        // never used to size an allocation before the bytes are trusted
        // (`SECURITY.md` §3).
        let hugeSide = 8200
        terminal.feed(Self.apc("a=T,i=1,f=32,s=\(hugeSide),v=\(hugeSide)", payload: "AAAA"))
        #expect(terminal.grid.imagePlacements.imageCount == 0)
    }

    /// The exact bytes a real `kitten icat --transfer-mode=stream` sent
    /// against a Release build —
    /// captured with `script(1)` off the pty, not synthesised. Two things
    /// about this specific capture matter and are exactly why it is kept
    /// verbatim rather than reduced to a minimal case: no `i=` (covered
    /// separately above) and, more consequentially, **unpadded base64** —
    /// 211 base64 characters, one short of a multiple of 4. `Foundation`'s
    /// `Data(base64Encoded:)` rejects that outright, and every one of this
    /// suite's *other* payloads is built with `Data.base64EncodedString()`,
    /// which always pads — so this is the one case in the file that would
    /// have shipped broken without a real client's own bytes to test
    /// against (`Performer+KittyGraphics.swift`'s `padded(_:)`).
    @Test("a real, unpadded-base64 capture from kitten icat decodes and places")
    func realCapturedUnpaddedTransmissionDecodesAndPlaces() {
        var terminal = Terminal(rows: 10, columns: 120)
        let control = "a=T,q=2,f=100,s=64,v=64"
        let payload =
            "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAZUlEQVR42u3SMQ0AMAwDQSMxf1AF06goGukGSz96uJy2b0sjq99P"
                + "ZPX7WRBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQ+j8u7zaBAC9w"
                + "5vsAAAAASUVORK5CYII"
        #expect(payload.count % 4 != 0, "this capture is the unpadded case on purpose")

        terminal.feed(Self.apc(control, payload: payload))

        let placements = terminal.grid.imagePlacements.orderedPlacements()
        #expect(placements.count == 1)
        #expect(terminal.grid.imagePlacements.imageCount == 1)
        let image = placements.first.flatMap { terminal.grid.imagePlacements.image($0.imageID) }
        #expect(image?.format == .png)
        #expect(image?.bytes.count == 158, "the correctly-decoded PNG's real byte count")
        #expect(image?.bytes.prefix(8).elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) == true)
    }
}
