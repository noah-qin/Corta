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
import Synchronization
import Testing

@testable import Corta

@MainActor
struct SimulatorDeviceControlTests {
    private let name = UUID().uuidString
    private var device: CortaIPCDevice {
        CortaIPCDevice(udid: "android:" + name, name: "Fold", runtime: "35", state: "Booted", platform: "android")
    }

    enum State: CaseIterable {
        case missing, shutdown, booting, waiting, changing, recording, ready, noSerial, unknownPosture
    }

    private func installFold() {
        let location = URL(fileURLWithPath: "/fixture")
        let metadata = AndroidAVDMetadata(
            avdName: name, displayName: "Fold", apiLevel: "35", avdDirectoryURL: location, iniURL: location,
            lcdWidth: 1080, lcdHeight: 2000, lcdDensity: 400, hasHinge: true)
        AndroidEmulatorManager.metadataByAVDCache.withLock { $0[name] = metadata }
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "fake" }
    }

    private func removeFold() {
        AndroidEmulatorManager.metadataByAVDCache.withLock { $0[name] = nil }
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = nil }
    }

    @Test(arguments: State.allCases)
    func menuAndBarUseTheSameDispatchRules(state: State) async {
        installFold()
        defer { removeFold() }
        let model = SimulatorSidebarModel()
        if state != .missing { model.device = device }
        if state == .shutdown { model.device?.state = "Shutdown" }
        if state == .noSerial { AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = nil } }
        if state != .unknownPosture { model.androidPosture = .closed }
        model.isBooting = state == .booting
        model.isChangingHinge = state == .changing
        model.showsWaitingPlaceholder = state == .waiting
        model.isRecording = state == .recording
        let controls = model.deviceControls
        let input = [.recording, .ready, .noSerial, .unknownPosture].contains(state)
        #expect(controls.allows(.input) == input)
        #expect(controls.allows(.rotate) == input)
        #expect(controls.allows(.display) == (state == .ready || state == .unknownPosture))
        #expect(controls.allows(.hinge) == (state == .ready))

        var keys: [String] = []
        model.onAndroidKey = { key, action in
            #expect(action == .press)
            keys.append(key.key)
        }
        for key in [AndroidEmulatorManager.HardwareKey.power, .volumeUp, .volumeDown] {
            controls.press(key, on: model)
        }
        #expect(keys == (input ? ["Power", "AudioVolumeUp", "AudioVolumeDown"] : []))
        var calls = 0
        controls.perform(.input, on: model) { calls += 1 }
        controls.perform(.rotate, on: model) { calls += 1 }
        #expect(calls == (input ? 2 : 0))

        let dispatches = Mutex<[String]>([])
        let task = controls.applyAndroidControl(on: model, action: .hinge) { serial in
            dispatches.withLock { $0.append(serial) }
        }
        let duplicate = controls.applyAndroidControl(on: model, action: .hinge) { _ in
            Issue.record("Repeated hinge command")
        }
        #expect(duplicate == nil)
        await task?.value
        let dispatched = dispatches.withLock { $0 }
        #expect(dispatched == (state == .ready ? ["fake"] : []))
    }

    @Test func expiredMenuCannotRetargetOrInvertAnAction() async {
        installFold()
        defer { removeFold() }
        let model = SimulatorSidebarModel()
        model.device = device
        model.androidPosture = .closed
        let controls = model.deviceControls
        #expect(controls.hingeAction == .unfold)
        model.androidPosture = .open
        #expect(model.deviceControls.hingeAction == .fold)
        #expect(!controls.accepts(.hinge, current: model.deviceControls))
        model.androidPosture = .closed
        let pending = controls.applyAndroidControl(on: model) { _ in
            Issue.record("Dispatched after the target expired")
        }
        #expect(pending != nil)
        model.invalidateActions()
        await pending?.value
        model.onAndroidKey = { _, _ in Issue.record("Sent a key to a stale target") }
        controls.press(.power, on: model)
        let refreshed = model.deviceControls
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "replacement" }
        refreshed.press(.volumeUp, on: model)
        #expect(!refreshed.accepts(.display, current: model.deviceControls))
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "fake" }
        model.device = nil
        model.device = device
        refreshed.press(.volumeDown, on: model)
        refreshed.perform(.rotate, on: model) { Issue.record("Rotated after re-selection") }
        #expect(!refreshed.accepts(.display, current: model.deviceControls))
    }
}
