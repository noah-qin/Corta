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

import AppKit
import CortaIPC
import Testing

@testable import Corta

struct SimulatorLaunchTests {
    @MainActor @Test func ownershipKeepsCaseDistinctAVDsSeparate() {
        let tracker = SimulatorLifecycleTracker()
        let first = UUID(), second = UUID()
        let owned = "android:Twin", external = "android:twin"
        tracker.markBootedByCorta(udid: owned)
        tracker.attach(owned, window: first)
        tracker.attach(external, window: second)
        #expect(tracker.canClose(owned, releasing: first))
        #expect(!tracker.canClose(external, releasing: second))
        tracker.attach(owned, window: second)
        #expect(!tracker.canClose(owned, releasing: first))
        tracker.attach(nil, window: second)
        tracker.markShutdown(udid: external)
        #expect(tracker.canClose(owned, releasing: first))
        #expect(tracker.drainOwnedUDIDs() == [owned])
        #expect(tracker.drainOwnedUDIDs().isEmpty)
        #expect(!tracker.canClose(owned, releasing: first))
    }

    @MainActor @Test func oneLaunchPerDeviceThroughTransientScans() async {
        let registry = SimulatorDeviceRegistry()
        var phone = CortaIPCDevice(udid: "android:Pixel", name: "Pixel", runtime: "Android",
                                   state: "Shutdown", platform: "android")
        let gate = AsyncStream<Void>.makeStream()
        let job = registry.launch(phone) {
            for await _ in gate.stream { break }
            try Task.checkCancellation()
        }
        defer { gate.continuation.finish() }
        let duplicate = registry.launch(phone) { Issue.record("Started a second emulator") }
        #expect(job == duplicate)
        #expect(registry.isStarting("android:Pixel"))
        #expect(!registry.isStarting("android:pixel"))
        #expect(registry.includingLaunches([]).first?.state == "Booting")
        phone.state = "Booted"
        #expect(registry.includingLaunches([phone]).map(\.state) == ["Booting"])
        gate.continuation.finish()
        await job.value
        #expect(!registry.isStarting(phone.udid))
        #expect(registry.includingLaunches([phone]).first?.state == "Booted")
        #expect(registry.launchRevision == 1)
    }

    @MainActor @Test func backgroundCompletionDoesNotChangeSelectionOrError() async {
        let first = CortaIPCDevice(udid: UUID().uuidString, name: "A", runtime: "iOS", state: "Shutdown")
        let second = CortaIPCDevice(udid: UUID().uuidString, name: "B", runtime: "iOS", state: "Shutdown")
        let controller = SimulatorSidebarViewController()
        controller.model.availableDevices = [first, second]
        controller.model.device = first
        controller.model.selectedDeviceUDID = first.udid
        let registry = SimulatorDeviceRegistry.shared
        let gate = AsyncStream<Void>.makeStream()
        let job = registry.launch(first) { for await _ in gate.stream { break } }
        defer { gate.continuation.finish(); controller.stop() }
        controller.selectDevice(second)
        #expect(!controller.model.isBooting)
        controller.selectDevice(first)
        #expect(controller.model.isBooting)
        controller.selectDevice(second)
        #expect(controller.chromeTask == nil)
        #expect(controller.model.transitionOverlay == nil)
        controller.model.lastError = "B"
        gate.continuation.finish()
        await job.value
        #expect(!job.isCancelled)
        var completed = first
        completed.state = "Booted"
        controller.launchChanged(completed, error: nil)
        #expect(controller.model.availableDevices.first?.state == "Booted")
        controller.launchChanged(first, error: "A")
        #expect(controller.model.device?.udid == second.udid)
        #expect(controller.model.lastError == "B")
        #expect(!controller.model.isBooting)
    }

    /// Start from the actual sidebar and switch in both directions before
    /// either guest is ready. Only allow disposable, explicitly named devices.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_SWITCH_DUO"] != nil))
    func switchingDuringColdStart() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_SWITCH_DUO"])
        let serial = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Pixel_10")
        let android = await AndroidEmulatorManager.listDevices()
        let ios = try await SimctlManager.listDevices()
        let pixel = try #require(android.first { $0.udid == serial && $0.state == "Shutdown" })
        let duo = try #require(ios.first {
            $0.udid == id && $0.state == "Shutdown" && $0.name.hasPrefix("Corta-Isolated-")
        })
        let controller = SimulatorSidebarViewController()
        defer { controller.stop() }
        controller.show(device: pixel, bundleId: nil, initialImage: nil, isBooting: false)
        controller.bootSelectedDevice()
        try await Task.sleep(for: .seconds(1))
        try #require(controller.model.isBooting, "\(controller.model.lastError ?? "")")
        controller.selectDevice(duo)
        controller.bootSelectedDevice()
        try #require(controller.model.isBooting)
        controller.selectDevice(pixel)
        try #require(controller.model.isBooting)
        let clock = ContinuousClock()
        let end = clock.now + .seconds(150)
        while clock.now < end && (SimulatorDeviceRegistry.shared.isStarting(id)
                                    || SimulatorDeviceRegistry.shared.isStarting(serial)) {
            try await Task.sleep(for: .milliseconds(200))
            try #require(controller.model.device?.udid == pixel.udid)
        }
        try #require(controller.model.isActiveBooted, "\(controller.model.lastError ?? "")")
        let ready = try #require(controller.model.availableDevices.first { $0.udid == duo.udid })
        controller.selectDevice(ready)
        try #require(controller.model.isActiveBooted, "\(controller.model.lastError ?? "")")
        #expect(await AndroidEmulatorManager.resolvedSerial(for: serial) != nil)
        #expect(try await SimctlManager.listDevices().contains { $0.udid == id && $0.state == "Booted" })
    }
}
