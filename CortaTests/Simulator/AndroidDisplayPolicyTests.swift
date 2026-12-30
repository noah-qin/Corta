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
import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Corta

struct AndroidDisplayPolicyTests {
    @Test func lockRequiresReadbackAndAcceptsDelayedGuestUpdate() async throws {
        let calls = Mutex([[String]]())
        try await AndroidRotationPolicy.locked(1).verify { arguments in
            let attempt = calls.withLock { $0.append(arguments); return $0.count }
            return attempt < 3 ? "free" : "lock 1\n"
        }
        #expect(calls.withLock { $0 } == [["lock", "1"], [], []])
        #expect(AndroidRotationPolicy.parse("lock 3") == .locked(3))
        #expect(AndroidRotationPolicy.parse("free\n") == .automatic)
        #expect(AndroidRotationPolicy.parse("lock 4") == nil)
        #expect(AndroidRotationPolicy.parse("ERROR: lock 0") == nil)
        await #expect(throws: CortaIPCError.self) {
            try await AndroidRotationPolicy.automatic.verify { _ in "lock 1" }
        }
    }

    @Test func currentDefaultDisplayDrivesVisibleCoordinates() async throws {
        let report = """
        Display: mDisplayId=1
        init=700x800 cur=700x800
        Display: mDisplayId=0
        init=720x1280 cur=1280x720
        """
        let size = try #require(SimulatorAutomation.currentSize(report))
        #expect(size == CGSize(width: 1280, height: 720))
        let point = CGPoint(x: 247.0 / 720, y: 854.0 / 1280)
        let pixel = AndroidEmulatorManager.panelPixel(point, size: size)
        #expect(pixel.x == 439 && pixel.y == 480)
        #expect(SimulatorAutomation.currentSize("mDisplayId=1 cur=720x1280") == nil)
        #expect(SimulatorAutomation.currentSize("mDisplayId=0\nmDisplayId=2 cur=720x1280") == nil)
        let resolved = try await AndroidEmulatorManager.resolveDisplayPixelSize(
            serial: "test", udid: "android:test", hint: size)
        #expect(resolved == size)
    }

    /// Use an isolated AVD locked to landscape with the physical panel upright.
    /// Read only. The caller owns the device and its rotation policy.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_ROTATED_AVD"] != nil))
    func exportedScreenshotFollowsLockedGuestInsteadOfPhysicalPanel() async throws {
        typealias Manager = AndroidEmulatorManager
        let name = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_ROTATED_AVD"])
        let id = Manager.makeUDID(avdName: name)
        let devices = await Manager.listDevices()
        try #require(devices.filter { $0.state == "Booted" }.map(\.udid) == [id])
        let serial = try #require(await Manager.resolvedSerial(for: id))
        try #require(try await Manager.runningAVDName(serial) == name)
        let visible = try #require(await Manager.windowSize(serial: serial))
        let panel = try await SimulatorTempStorage.dimensions(AndroidEmulatorControl.screenshot(serial))
        try #require(visible.width > visible.height && panel.width < panel.height)
        let png = try await Manager.screenPNG(udid: id)
        let size = try SimulatorTempStorage.dimensions(png)
        #expect(CGSize(width: size.width, height: size.height) == visible)
        #expect(await Manager.windowSize(serial: serial) == visible)
    }

    @Test func transientBlankNeverErasesValidPixelsButPowerOffStillPublishes() throws {
        var gate = AndroidDisplayPower()
        #expect(gate.receive(empty: true) == .publish)
        #expect(gate.receive(empty: false) == .publish)
        guard case let .wait(first) = gate.receive(empty: true) else { Issue.record("Expected hold"); return }
        #expect(gate.receive(empty: true) == .ignore)
        #expect(gate.receive(empty: false) == .publish)
        let afterFrame = gate.confirm(first)
        #expect(!afterFrame)
        guard case let .wait(old) = gate.receive(empty: true) else { Issue.record("Expected hold"); return }
        gate.resubscribe()
        let afterRestart = gate.confirm(old)
        #expect(!afterRestart)
        guard case let .wait(last) = gate.receive(empty: true) else { Issue.record("Expected hold"); return }
        let accepted = gate.confirm(last)
        #expect(accepted)
        let twice = gate.confirm(last)
        #expect(!twice)
        #expect(gate.receive(empty: true) == .publish)
    }

    @Test func metadataAndPixelsSwitchTogetherWithoutReplayingAnOldOrientation() {
        let gate = AndroidSurfaceHandoff()
        let portrait = AndroidSurfaceState(hasSurface: true, size: CGSize(width: 720, height: 1280),
                                           display: .init(rotation: 0))
        let landscape = AndroidSurfaceState(hasSurface: true, size: CGSize(width: 1280, height: 720),
                                            display: .init(rotation: 1))
        let sequence = Mutex([String]())
        #expect(gate.submit(portrait) { sequence.withLock { $0.append("stale") } })
        #expect(!gate.submit(landscape) { sequence.withLock { $0.append("rotated") } })
        gate.present { frame in
            #expect(frame == landscape)
            sequence.withLock { $0.append("layout") }
        }
        #expect(!gate.submit(landscape) { sequence.withLock { $0.append("normal") } })
        #expect(sequence.withLock { $0 } == ["layout", "rotated", "normal"])
    }
}
