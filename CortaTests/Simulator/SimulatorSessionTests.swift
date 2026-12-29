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
import Foundation
import IOSurface
import QuartzCore
@preconcurrency import ScreenCaptureKit
import Synchronization
import Testing

@testable import Corta

struct SimulatorSessionTests {
    @Test func overlappingProbesShareWorkAndCancelIndependently() async throws {
        let count = Mutex(0)
        let pool = SimulatorProbes()
        let run: SimulatorProbes.Operation = {
            count.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(200))
            return .init(status: 0, stdout: Data(), stderr: Data())
        }
        let first = Task { try await pool.request("A", run: run) }
        let second = Task { try await pool.request("A", run: run) }
        try await Task.sleep(for: .milliseconds(50))
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await second.value.status == 0)
        #expect(count.withLock { $0 } == 1)
    }

    @Test func cancellationReapsTheChild() async throws {
        let start = ContinuousClock.now
        let child = Task { try await SimulatorCommand.run("/bin/sleep", ["20"], timeout: 25, timeoutCode: "LIMIT") }
        try await Task.sleep(for: .milliseconds(120))
        child.cancel()
        await #expect(throws: CancellationError.self) { try await child.value }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @MainActor @Test func windowsKeepIndependentOwnership() {
        let registry = SimulatorLifecycleTracker()
        let first = UUID(), second = UUID()
        registry.attach("a", window: first)
        registry.attach("A", window: second)
        #expect(!registry.canClose("a", releasing: first))
        registry.markBootedByCorta(udid: "a")
        #expect(!registry.canClose("A", releasing: first))
        registry.attach("B", window: second)
        #expect(registry.canClose("A", releasing: first))
        #expect(!registry.canClose("B", releasing: second))
        registry.markShutdown(udid: "A")
        #expect(!registry.canClose("a", releasing: first))
    }

    @Test func touchUsesEachTransformOnce() {
        var panel = SimulatorIntegratedPanel(id: 3, type: 0, orientation: 3, lit: true)
        panel.nativeOrientation = .landscapeRight
        let point = CGPoint(x: 0.25, y: 0.5)
        #expect(panel.digitizerPoint(point) == CGPoint(x: 0.75, y: 0.5))
        #expect(panel.digitizerPoint(point, surfaceLocal: true) == CGPoint(x: 0.5, y: 0.75))
        #expect(panel.digitizerPoint(CGPoint(x: -1, y: 2)) == CGPoint(x: 1, y: 0))
        #expect(SimctlManager.bootReportedFailure(Data("[01:02:03] Data Migration Failed (1)".utf8)))
    }

    @Test func restartFallbackRequiresAnUnsupportedCommand() {
        #expect(SimctlManager.rebootUnavailable(Data("Unrecognized subcommand: reboot".utf8)))
        #expect(SimctlManager.rebootUnavailable(Data("Unknown subcommand 'reboot'".utf8)))
        #expect(!SimctlManager.rebootUnavailable(Data("Unable to reboot device".utf8)))
        #expect(!SimctlManager.rebootUnavailable(Data("Invalid subcommand: list".utf8)))
        #expect(!SimctlManager.rebootUnavailable(Data("Data Migration Failed".utf8)))
    }

    @Test func futureResponseStillRequiresAnUnambiguousPanel() {
        let data = """
        {"info":{"jsonVersion":7,"outcome":"success"},"result":{"displays":[
            {"displayId":1,"type":{"integrated":{}},"primary":true,"currentOrientation":"rot0"}]}}
        """
        #expect(DeviceControlJSON.valid(Data(data.utf8)))
        #expect(!DeviceControlJSON.valid(Data(data.replacingOccurrences(of: "rot0", with: "???").utf8)))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_AVD"] == "Corta_Test_Resizable"))
    func androidLiveModes() async throws {
        let id = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Resizable")
        let devices = await AndroidEmulatorManager.listDevices()
        try #require(devices.contains { $0.udid == id && $0.state == "Booted" })
        let serial = try #require(await AndroidEmulatorManager.resolvedSerial(for: id))
        let initial = try await AndroidEmulatorControl.displayMode(serial: serial)
        let sizes = try #require(AndroidEmulatorManager.metadata(for: id)?.modeSizes)
        let frames = Mutex(0)
        let received = Mutex<AndroidEmulatorMessages.Mode?>(nil)
        let stream = AndroidScreenStream(udid: id, serial: serial, displaySize: try #require(sizes[initial]),
            longEdge: 960, modeSizes: sizes,
            metadata: { display in received.withLock { $0 = display.mode } }, onSurfaceUpdate: { surface, _ in
                if surface != nil { frames.withLock { $0 += 1 } }
            }, onFailure: { _ in Issue.record("Stream failed") })
        stream.start()
        defer { stream.stop() }
        try await Task.sleep(for: .seconds(2))
        #expect(frames.withLock { $0 } > 0)
        let geometry = try #require(await AndroidEmulatorManager.displayGeometry(for: id, serial: serial))
        var transitions = 0
        for mode in [AndroidEmulatorMessages.Mode.phone, .tablet, .desktop, .foldable, .phone] {
            guard let size = sizes[mode], geometry.supports(size) else { continue }
            if try await AndroidEmulatorControl.displayMode(serial: serial) == mode { continue }
            let count = frames.withLock { $0 }
            try await AndroidEmulatorControl.setDisplayMode(mode, serial: serial, udid: id)
            let deadline = ContinuousClock.now + .seconds(6)
            while frames.withLock({ $0 <= count }) || received.withLock({ $0 != mode }),
                ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            print("Corta AVD \(mode) frames \(frames.withLock { $0 } - count)")
            #expect(received.withLock { $0 } == mode)
            #expect(frames.withLock { $0 } > count)
            transitions += 1
        }
        #expect(transitions > 0, "The selected AVD must support a change of display mode")
    }

    @Test func resizableNeedsHiddenControllerAndGuestModeSupport() throws {
        let args = AndroidEmulatorManager.launchArguments(avdName: "Test", resizable: true)
        #expect(args.contains("-qt-hide-window") && !args.contains("-no-window"))
        #expect(AndroidEmulatorManager.launchArguments(avdName: "Phone").contains("-no-window"))
        let sample = #"DisplayDeviceInfo{"Built-in Screen": uniqueId="local:1", 1080 x 2400, supportedModes ["#
            + "{id=1, width=1920, height=1200, fps=60.0}, {id=2, width=1080, height=2400, fps=60.0}]}"
        let geometry = try #require(AndroidDisplayGeometry.parse(sample, panel: .zero))
        #expect(geometry.supports(CGSize(width: 1920, height: 1200)))
        #expect(!geometry.supports(CGSize(width: 1920, height: 1080)))
        #expect(AndroidEmulatorMessages.displayMode([]) == .phone)
        #expect(AndroidEmulatorMessages.displayModeRequest(.tablet) == [8, 2])
    }

    @Test func lcdStreamDropsObsoleteSelections() throws {
        let renderer = SimulatorMetalRenderer()
        let old = renderer.beginSession()
        let latest = renderer.beginSession()
        #expect(old != latest)
        let surface = try #require(IOSurface(properties: [.width: 8, .height: 8, .bytesPerElement: 4]))
        renderer.update(surface: surface, session: old)
        #expect(!renderer.hasSurface)
        renderer.update(surface: surface, session: latest)
        #expect(renderer.hasSurface)
        renderer.update(surface: nil, session: old)
        #expect(renderer.hasSurface)
        renderer.update(surface: nil, session: latest)
        #expect(!renderer.hasSurface)
        #expect(!renderer.hasPresented)
    }

    // Explicit opt-in. Use only already booted simulators. Never sends UI events.
}

extension SimulatorSessionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_STREAM_PROBE"] != nil))
    func firstSurface() async throws {
        let ids = (ProcessInfo.processInfo.environment["CORTA_STREAM_PROBE"] ?? "").split(separator: ",")
        try #require(!ids.isEmpty, "CORTA_STREAM_PROBE needs at least one device")
        for id in ids {
            let udid = String(id)
            let panel = try await SimulatorIntegratedPanel.confirmed(udid: udid)
            var samples = [Double]()
            for index in 0..<10 {
                let start = CACurrentMediaTime()
                let result = Mutex<Double?>(nil)
                // Simulate a stale cache after folding in another window.
                let other = panel.integratedIDs.first { $0 != panel.id }
                let stale = other.map { SimulatorIntegratedPanel(id: $0, type: 0, orientation: 1, lit: true) }
                let hint = index.isMultiple(of: 2) ? stale : panel
                let stream = SimulatorScreenStream(udid: udid, initial: hint,
                    onSurfaceUpdate: { surface, _ in
                        guard let surface, surface.width > 0, surface.height > 0 else { return }
                        result.withLock { if $0 == nil { $0 = (CACurrentMediaTime() - start) * 1_000 } }
                    }, onFrame: {}, onOrientationChange: { _ in }, onFailure: { _ in })
                stream.start()
                defer { stream.stop() }
                while result.withLock({ $0 == nil }) && CACurrentMediaTime() - start < 6 {
                    try await Task.sleep(for: .milliseconds(5))
                }
                try #require(stream.confirmedPanel?.id == panel.id)
                samples.append(try #require(result.withLock { $0 }))
            }
            print("Corta live surface (\(panel.integratedIDs.count) displays) ms = \(samples.sorted())")
        }
    }

}

extension SimulatorSessionTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_LIVE_WINDOW"] != nil))
    func sidebarPipeline() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_LIVE_WINDOW"])
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first { $0.udid == id })
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
        let sidebar = SimulatorSidebarViewController()
        let window = NSPanel(contentRect: NSRect(x: 40, y: 60, width: 320, height: 620),
                             styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        window.contentViewController = sidebar
        window.setContentSize(NSSize(width: 320, height: 620))
        window.orderFront(nil)
        defer { sidebar.stop(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(4))
        #expect(sidebar.model.isPresenting)
        #expect(sidebar.view.bounds.size == NSSize(width: 320, height: 620))
        if panel.integratedIDs.count == 2 {
            #expect(sidebar.model.nativeDisplayID == id)
            #expect(sidebar.screenStream == nil)
        } else {
            #expect(sidebar.screenStream?.confirmedPanel?.id == panel.id)
            #expect(sidebar.model.liveSurfaceSize != .zero)
            #expect(sidebar.liveDisplayController.renderer.hasPresented)
            if ProcessInfo.processInfo.environment["CORTA_SWITCH_TEST"] == "1" {
                try await verifySwitches(sidebar: sidebar, device: device, devices: devices)
            }
        }
        if ProcessInfo.processInfo.environment["CORTA_XCUI_DEVICE"] == id,
           device.name.hasPrefix("Corta-Isolated-") {
            try await verifyRunner(device: device, sidebar: sidebar)
            if ProcessInfo.processInfo.environment["CORTA_TEST_FIXTURE"] == "1" {
                sidebar.model.frameStyle = .screen
                try await Task.sleep(for: .seconds(7))
                #expect(sidebar.model.nativeDisplayID == nil)
                #expect(sidebar.liveDisplayController.renderer.hasPresented)
            }
        }
        let epoch = sidebar.streamEpoch
        sidebar.changeVisibility(visible: false)
        try await Task.sleep(for: .milliseconds(300))
        sidebar.changeVisibility(visible: true)
        #expect(sidebar.streamEpoch == epoch)
        #expect(sidebar.model.isPresenting)
    }

    @MainActor private func verifySwitches(
        sidebar: SimulatorSidebarViewController, device: CortaIPCDevice, devices: [CortaIPCDevice]
    ) async throws {
        let renderer = sidebar.liveDisplayController.renderer
        var samples = [Double]()
        for _ in 0..<10 {
            sidebar.stopLiveStream(resetOrientation: false)
            let start = CACurrentMediaTime()
            sidebar.startLiveStream(for: device.udid)
            while !renderer.hasPresented && CACurrentMediaTime() - start < 2 {
                try await Task.sleep(for: .milliseconds(2))
            }
            try #require(renderer.hasPresented)
            samples.append((CACurrentMediaTime() - start) * 1_000)
        }
        print("Corta warm single-screen reattach presented ms \(samples.sorted())")
        let other = try #require(devices.first {
            $0.udid != device.udid && $0.name.hasPrefix("Corta-Isolated-") && $0.state == "Booted"
        })
        for index in 0..<20 {
            sidebar.selectDevice(index.isMultiple(of: 2) ? other : device)
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .seconds(4))
        #expect(sidebar.model.device?.udid == device.udid)
        #expect(sidebar.model.nativeDisplayID == nil)
        #expect(renderer.hasPresented && sidebar.screenStream?.confirmedPanel != nil)
    }

    @MainActor @Test func renamedDuoRequestsNativeBeforeLoadingTheChrome() {
        let id = UUID().uuidString
        SimctlManager.deviceTypeByUDIDCache.withLock {
            $0[id] = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
        }
        defer { SimctlManager.deviceTypeByUDIDCache.withLock { $0[id] = nil } }
        let model = SimulatorSidebarModel()
        defer { model.device = nil }
        model.device = .init(udid: id, name: "Renamed", runtime: "iOS", state: "Booted")
        #expect(model.wantsNativeDisplay)
        model.frameStyle = .screen
        #expect(!model.wantsNativeDisplay)
    }

    @Test func switchingDigitizersPreservesPickerAxes() {
        var cover = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        var inner = SimulatorIntegratedPanel(id: 3, type: 0, orientation: 3, lit: true)
        inner.integratedIDs = [1, 3]
        inner.primaryID = 1
        cover.integratedIDs = [1, 3]
        cover.primaryID = 1
        for pose in [SimctlManager.PhysicalOrientation.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
            cover.deviceOrientation = pose
            inner.deviceOrientation = pose.rotated(.right)
            #expect(cover.chassisOrientation == pose)
            #expect(inner.chassisOrientation == pose)
            #expect(inner.previewOrientation(nativeDuo: false) == .landscapeRight)
        }
    }
}

extension SimulatorSessionTests {
    @MainActor private func verifyRunner(device: CortaIPCDevice, sidebar: SimulatorSidebarViewController) async throws {
        for angle in [90, 130, 180, 0] {
            let start = CACurrentMediaTime()
            var params = CortaIPCParams()
            params.operation = String(angle)
            _ = try await CortaIPCRouter.execute(.simHinge, params,
                device: device, pane: "probe", sidebar: sidebar)
            print("Corta hinge \(angle) verified ms \((CACurrentMediaTime() - start) * 1000)")
            try await Task.sleep(for: .milliseconds(650))
            let id = device.udid
            let current = try await SimulatorIntegratedPanel.confirmed(udid: id)
            #expect((current.id == current.primaryID) == (angle == 0))
            #expect(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
            let result = try await SimulatorAutomation.inspect(
                udid: id, sizeHint: current.visibleSize, requiresID: true)
            #expect(result.source == "xcui")
            #expect(result.elements.contains { $0.identifier == "corta.probe.button" })
            if angle == 180 || angle == 0 {
                try await verifyFixture(device: device, sidebar: sidebar, panel: current, name: "hinge-\(angle)")
            }
        }
        for direction in [SimctlManager.RotationDirection.right, .left, .left, .right] {
            let before = try await SimulatorIntegratedPanel.confirmed(udid: device.udid)
            _ = try await SimctlManager.rotate(udid: device.udid, direction: direction)
            try await Task.sleep(for: .milliseconds(600))
            let after = try await SimulatorIntegratedPanel.confirmed(udid: device.udid)
            print("Corta pose", before.deviceOrientation as Any, direction, after.deviceOrientation as Any)
            #expect(after.chassisOrientation == before.chassisOrientation?.rotated(direction))
            #expect(after.id == before.id)
            try await verifyFixture(device: device, sidebar: sidebar, panel: after, name: "pose-\(after.orientation)")
            if after.chassisOrientation?.isLandscape == true {
                try await CortaIPCRouter.switchPanel(device, opening: true, sidebar: sidebar, angle: 180)
                let inner = try await SimulatorIntegratedPanel.confirmed(udid: device.udid)
                #expect(inner.chassisOrientation == after.chassisOrientation && inner.id != before.id)
                try await CortaIPCRouter.switchPanel(device, opening: false, sidebar: sidebar, angle: 0)
                let cover = try await SimulatorIntegratedPanel.confirmed(udid: device.udid)
                #expect(cover.chassisOrientation == after.chassisOrientation && cover.id == before.id)
            }
        }
    }

    /// Restrict input and captures to this test's nonactivating panel,
    /// the disposable simulator, and the identified fixture button.
    @MainActor func verifyFixture(
        device: CortaIPCDevice, sidebar: SimulatorSidebarViewController, panel: SimulatorIntegratedPanel, name: String
    ) async throws {
        guard ProcessInfo.processInfo.environment["CORTA_TEST_FIXTURE"] == "1",
              DiagnosticsEnvironment.xcuiBundle() == "dev.noahqin.corta.tests.CortaProbe" else { return }
        let size = try #require(panel.visibleSize)
        let id = device.udid
        func button() async throws -> CortaIPCElement {
            let result = try await SimulatorAutomation.inspect(udid: id, sizeHint: size, requiresID: true)
            try #require(result.source == "xcui")
            return try #require(result.elements.first { $0.identifier == "corta.probe.button" })
        }
        let target = try await button()
        let bounds = target.bounds
        var params = CortaIPCParams()
        params.x = Double(bounds[0] + bounds[2]) / 2
        params.y = Double(bounds[1] + bounds[3]) / 2
        params.units = "px"
        _ = try await CortaIPCRouter.execute(.simTap, params, device: device, pane: "probe", sidebar: sidebar)
        try await Task.sleep(for: .milliseconds(300))
        let changed = try await button()
        print("Corta tapped", name, target.text, changed.text)
        #expect(changed.text != target.text)
        if let window = sidebar.view.window, ProcessInfo.processInfo.environment["CORTA_TEST_CAPTURE"] == "1" {
            try await captureFixture(window: window, name: name)
        }
    }

    @MainActor private func captureFixture(window: NSWindow, name: String) async throws {
        let own = try await SCShareableContent.currentProcess
        let item = try #require(own.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: item)
        let settings = SCStreamConfiguration()
        settings.width = Int(window.frame.width * window.backingScaleFactor)
        settings.height = Int(window.frame.height * window.backingScaleFactor)
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("Corta-\(name)-\(UUID()).png")
        try png.write(to: destination, options: .withoutOverwriting)
        print("Corta fixture", destination.path)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_PRESENT"] == "1"))
    func presentSixtyHertz() async throws {
        let view = SimulatorMetalSurfaceView(frame: NSRect(x: 0, y: 0, width: 320, height: 580))
        let display = SimulatorLiveDisplayController()
        let window = NSPanel(contentRect: view.frame, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
        window.contentView = view
        display.attach(view)
        window.orderFront(nil)
        defer { display.setPaused(true); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        let surfaces = try (0..<3).map { index in
            let surface = try #require(IOSurface(properties: [.width: 960, .height: 1740,
                .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]))
            surface.lock(options: [], seed: nil)
            memset(surface.baseAddress, Int32(80 + index), surface.bytesPerRow * surface.height)
            surface.unlock(options: [], seed: nil)
            return surface
        }
        let start = ContinuousClock.now
        for index in 0..<300 {
            try await Task.sleep(until: start + .nanoseconds(1_000_000_000 * index / 60), tolerance: .microseconds(300))
            display.update(surface: surfaces[index % 3])
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(display.renderer.hasPresented)
    }
}
