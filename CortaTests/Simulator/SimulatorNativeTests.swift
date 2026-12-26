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
import Foundation
import Testing

@testable import Corta

struct SimulatorNativeTests {
    typealias Message = AndroidEmulatorMessages
    typealias Event = AndroidEmulatorInput.Event

    @Test func sourceMetadataUsesPanelCoordinates() throws {
        let folded = [UInt8](arrayLiteral: 8, 100, 16, 80, 24, 11, 32, 12)
        var format = Message.field(2, bytes: [8, 1])
        format += Message.field(7, bytes: folded) + Message.field(8, varint: 1)
        let packet = Message.field(1, bytes: format) + [40, 4, 48, 72]
        let frame = try #require(Message.frame(from: packet[...]))
        #expect(frame.sequence == 4)
        #expect(frame.timestampUs == 72)
        #expect(frame.display.mode == .foldable)
        #expect(frame.display.orientation == .landscapeLeft)
        #expect(frame.display.folded == CGRect(x: 11, y: 12, width: 100, height: 80))
        let first = frame.display.pixel(.zero, panel: CGSize(width: 400, height: 600))
        #expect(first.x == 110 && first.y == 12)
        let last = frame.display.pixel(CGPoint(x: 1, y: 1), panel: CGSize(width: 400, height: 600))
        #expect(last.x == 11 && last.y == 91)
    }

    @Test func rejectsDamagedMetadata() {
        #expect(Message.frame(from: [10, 4, 18, 2, 8, 4]) == nil)
        #expect(Message.frame(from: [10, 4, 58, 2, 8, 128]) == nil)
        #expect(Message.frame(from: [10, 2, 18, 0])?.display.orientation == .portrait)
        #expect(Message.posture([24, 2]) == .halfOpen)
        #expect(Message.posture([24, 99]) == nil)
    }

    @Test func sourceGapsHandleWrapAndNewSubscriptions() {
        var metrics = AndroidStreamStatistics()
        metrics.record(.init(sequence: UInt64(UInt32.max)), generation: 1)
        metrics.record(.init(sequence: 0), generation: 1)
        metrics.record(.init(sequence: 3), generation: 1)
        metrics.record(.init(sequence: 37, timestampUs: 101), generation: 2)
        #expect(metrics.skipped == 2)
        #expect(metrics.received == 4)
        #expect(metrics.timestampUs == 101)
    }

    @Test func orderedInputCarriesBothFingersAndWheel() throws {
        let contacts = Message.touch(x: 10, y: 20, pressed: true)
            + Message.touch(x: 20, y: 10, pressed: true, id: 1)
        let payload = try #require(Event.contacts(contacts).streamPayload)
        #expect(Message.nested(2, in: payload[...]) == contacts[...])
        #expect(Event.mouse(x: 10, y: 20, buttons: 2).streamPayload?.first == 26)
        #expect(Event.key("GoHome", .press).streamPayload?.first == 10)
        #expect(Event.wheel(dx: -1, dy: 2).streamPayload?.first == 50)
        #expect(Event.clipboard("text").streamPayload == nil)
    }

    @Test func successfulTerminationAloneDoesNotImplyBooted() {
        #expect(SimctlManager.bootReportedFailure(Data("Data Migration Failed".utf8)))
        #expect(!SimctlManager.bootReportedFailure(Data("Finished".utf8)))
    }
}
