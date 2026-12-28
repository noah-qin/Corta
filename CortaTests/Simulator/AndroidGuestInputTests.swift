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

@testable import Corta

struct AndroidGuestInputTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_INPUT_SERIAL"] != nil))
    func releasesOnDisconnectAndAcceptsAnotherDrag() async throws {
        let serial = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_INPUT_SERIAL"])
        try #require(serial.hasPrefix("emulator-") && UInt16(serial.dropFirst(9)) != nil)
        let sdk = try #require(AndroidSDKLocator.locate())
        func adb(_ arguments: String...) async throws -> String {
            let result = try await AndroidEmulatorManager.runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial] + arguments,
                environment: sdk.environment, timeoutSeconds: 6)
            try #require(result.status == 0)
            return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let device = try await adb("emu", "avd", "name").split(whereSeparator: \.isNewline).first
        try #require(device == "Corta_Test_Input_37_0" || device == "Corta_Test_Input_37_2")
        let size = try await adb("shell", "wm", "size")
        try #require(size == "Physical size: 1080x2400")
        let probe = "dev.noahqin.corta.probe"
        let pid = try await adb("shell", "pidof", probe)
        try #require(Int32(pid) != nil)
        func actions() async throws -> [String] {
            let records = try await adb("logcat", "-d", "--pid=\(pid)", "-s", "CortaProbeInput:I", "-v", "raw")
                .split(whereSeparator: \.isNewline)
            let index = try #require(records.lastIndex(of: "ready"))
            return records.dropFirst(index + 1).filter { $0.hasPrefix("ACTION_") }.map(String.init)
        }

        var previous = try await actions()
        for legacy in [false, true] {
            for mouse in [false, true] {
                let client = AndroidEmulatorInput(legacy: legacy ? [serial] : [])
                defer { client.invalidate(serial: serial) }
                for disconnect in [false, true, false] {
                    // A system dialog may cover a resumed activity.
                    let windows = try await adb("shell", "dumpsys", "window", "displays")
                    try #require(windows.split(whereSeparator: \.isNewline).contains {
                        $0.contains("mCurrentFocus=Window{") && $0.contains(" " + probe + "/")
                    })
                    try await drag(client, serial: serial, mouse: mouse, disconnect: disconnect)
                    var events = [String]()
                    for _ in 0..<10 {
                        try await Task.sleep(for: .milliseconds(120))
                        let current = try await actions()
                        try #require(current.starts(with: previous))
                        events = Array(current.dropFirst(previous.count))
                        if events.last == "ACTION_UP" { break }
                    }
                    print("Corta guest input", serial, legacy, mouse, disconnect, events)
                    try #require(events.count >= 3 && events.first == "ACTION_DOWN" && events.last == "ACTION_UP")
                    #expect(events.dropFirst().dropLast().allSatisfy { $0 == "ACTION_MOVE" })
                    previous += events
                }
            }
        }
    }

    private func drag(_ input: AndroidEmulatorInput, serial: String, mouse: Bool, disconnect: Bool) async throws {
        for step in 0...6 {
            if step == 6 && disconnect {
                input.invalidate(serial: serial)
                return
            }
            let x = 280 + min(step, 5) * 80
            let event: AndroidEmulatorInput.Event = mouse
                ? .mouse(x: x, y: 1100, buttons: step < 6 ? 1 : 0)
                : .touch(x: x, y: 1100, pressed: step < 6, isDrag: step > 0 && step < 6)
            input.send(serial: serial, event)
            try await Task.sleep(for: .milliseconds(step == 0 ? 100 : 40))
        }
    }
}
