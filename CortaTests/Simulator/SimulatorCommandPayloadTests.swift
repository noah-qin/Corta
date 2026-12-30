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

import CortaIPC
import Foundation
import Testing

@testable import Corta

struct SimulatorCommandPayloadTests {
    @Test(arguments: [
        ["pinch", "out", "--x", "0.1", "--y", "0.9"],
        ["hinge", "90"], ["rotate", "left"], ["text", "示例 🧭"],
        ["record", "retry", "--out", "/fixture/示例 capture.mp4"],
        ["run", "--app", "/fixture/示例 app.apk", "--platform", "android"],
        ["wait", "--text", "Ready", "--timeout", "1"],
    ])
    func jsonModePreservesGuardedOperation(arguments: [String]) throws {
        let guards = ["--expect-udid", "device-A", "--selection-epoch", "91"]
        let args = ["sim"] + arguments + guards
        guard case let .operation(action, params, false) = try CortaCLICommand.parse(args).get(),
            case let .operation(jsonAction, jsonParams, true) = try CortaCLICommand.parse(args + ["--json"]).get()
        else {
            Issue.record("Output mode changed the command shape")
            return
        }
        #expect(action == jsonAction && params == jsonParams)
        #expect(params.expectedUDID == "device-A" && params.selectionEpoch == 91)
        let data = try JSONEncoder().encode(jsonParams)
        let decoded = try JSONDecoder().decode(CortaIPCParams.self, from: data)
        #expect(decoded == params)
    }

    @Test(arguments: SimulatorLocationPreset.presets)
    func presetCoordinatesAgreeAcrossTransports(preset: SimulatorLocationPreset) throws {
        let lat = preset.latitude
        let lon = preset.longitude
        let parsed = try #require(SimctlManager.parseCoordinates("\(lat), \(lon)"))
        #expect(parsed.latitude == lat && parsed.longitude == lon)
        let args = AndroidEmulatorManager.formatGeoFixCommand(latitude: lat, longitude: lon)
        #expect(args.prefix(3) == ["emu", "geo", "fix"])
        try #require(args.count == 5)
        #expect(Double(args[3]) == lon && Double(args[4]) == lat)

        let bytes = AndroidEmulatorMessages.gps(lat, lon)
        try #require(bytes.count >= 18)
        #expect(bytes[0] == 17 && bytes[9] == 25)
        let values = [1, 10].map { offset in
            let bits = bytes[offset..<(offset + 8)].reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return Double(bitPattern: bits)
        }
        #expect(values == [lat, lon])
    }
}
