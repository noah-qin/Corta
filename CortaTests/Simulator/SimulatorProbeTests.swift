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
import IOSurface
import QuartzCore
import Synchronization
import Testing

@testable import Corta

/// Never runs in the normal test plan. Limit all interaction to disposable fixtures.
struct SimulatorProbeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_RESTART"] != nil))
    func restartDuo() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_RESTART"])
        let devices = try await SimctlManager.listDevices()
        try #require(devices.contains {
            $0.udid == id && $0.state == "Booted" && $0.name.hasPrefix("Corta-Isolated-")
        })
        let witness = try await restartWitness(udid: id)
        defer { if let witness { try? FileManager.default.removeItem(at: witness.url) } }
        for index in 1...10 {
            let start = CACurrentMediaTime()
            let route = try await SimctlManager.restart(udid: id)
            let warning = await SimulatorLifecycleTracker.shared.consumeMigrationWarning(id)
            let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
            try #require(panel.hingeAction != nil)
            if let witness {
                let current = try await probeDocuments(udid: id).appendingPathComponent(witness.url.lastPathComponent)
                let contents = try Data(contentsOf: current)
                try #require(contents == witness.contents)
                let launch = try await SimctlManager.runSimctl(
                    ["launch", id, "dev.noahqin.corta.tests.CortaProbe"], timeoutSeconds: 30)
                try #require(launch.status == 0)
            }
            print("Corta restart", index, "ready seconds", CACurrentMediaTime() - start,
                  "verified data", witness != nil, "route", route.rawValue, "migration warning", warning)
        }
    }

    private func restartWitness(udid: String) async throws -> (url: URL, contents: Data)? {
        guard ProcessInfo.processInfo.environment["CORTA_RESTART_WITNESS"] == "1" else { return nil }
        let url = try await probeDocuments(udid: udid).appendingPathComponent(UUID().uuidString)
        let contents = Data(UUID().uuidString.utf8)
        try contents.write(to: url, options: .withoutOverwriting)
        return (url, contents)
    }

    private func probeDocuments(udid: String) async throws -> URL {
        let result = try await SimctlManager.runSimctl(
            ["get_app_container", udid, "dev.noahqin.corta.tests.CortaProbe", "data"], timeoutSeconds: 5)
        let path = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        try #require(result.status == 0 && path.hasPrefix("/") && path.contains("/\(udid)/"))
        return URL(fileURLWithPath: path).appendingPathComponent("Documents", isDirectory: true)
    }

    private final class Pixel: Sendable {
        let white = Mutex<Bool?>(nil)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_LATENCY"] == "1"))
    func androidResponse() async throws {
        try #require(ProcessInfo.processInfo.environment["CORTA_TEST_AVD"] == "Corta_Test_Resizable")
        let id = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Resizable")
        let devices = await AndroidEmulatorManager.listDevices()
        try #require(devices.contains { $0.udid == id && $0.state == "Booted" })
        let serial = try #require(await AndroidEmulatorManager.resolvedSerial(for: id))
        let sdk = try #require(AndroidSDKLocator.locate())
        let activity = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "shell", "dumpsys", "activity", "activities"],
            environment: sdk.environment, timeoutSeconds: 5)
        try #require(String(decoding: activity.stdout, as: UTF8.self).split(separator: "\n").contains {
            $0.contains("esumedActivity") && $0.contains("dev.noahqin.corta.probe/.Probe")
        })
        try #require(try await AndroidEmulatorControl.displayMode(serial: serial) == .phone)
        let view = SimulatorMetalSurfaceView(frame: NSRect(x: 0, y: 0, width: 270, height: 600))
        let window = NSPanel(contentRect: view.frame, styleMask: [.nonactivatingPanel, .borderless],
                             backing: .buffered, defer: false)
        let display = SimulatorLiveDisplayController()
        window.contentView = view
        display.attach(view)
        window.orderFront(nil)
        defer { display.setPaused(true); window.orderOut(nil) }
        let animation = ProcessInfo.processInfo.environment["CORTA_TEST_ANIMATION"] == "1"
        let pixel = Pixel()
        let renderer = display.renderer
        let stream = AndroidScreenStream(udid: id, serial: serial, displaySize: CGSize(width: 1080, height: 2400),
            longEdge: 1536, onSurfaceUpdate: { surface, lease in
                guard let surface else { return }
                if !animation { Self.checkCenter(surface, received: lease.received, pixel: pixel) }
                renderer.update(surface: surface, lease: lease)
            }, onFailure: { _ in Issue.record("No Android frames") })
        if animation { stream.setDisplayPixelSize(CGSize(width: 432, height: 960)) }
        stream.start()
        defer { stream.stop() }
        try await Task.sleep(for: .seconds(2))
        if animation {
            let start = Self.cpuSeconds()
            print("Corta animation start", CACurrentMediaTime())
            try await Task.sleep(for: .seconds(12))
            print("Corta animation end", CACurrentMediaTime(), "cpu percent", (Self.cpuSeconds() - start) / 0.12)
            #expect(stream.metrics.received > 300)
        } else {
            try #require(pixel.white.withLock { $0 != nil })
            try await exerciseTouch(serial, pixel: pixel)
        }
        #expect(renderer.hasPresented)
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func checkCenter(_ surface: IOSurface, received: TimeInterval, pixel: Pixel) {
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let offset = surface.height / 2 * surface.bytesPerRow + surface.width / 2 * 4
        let white = surface.baseAddress.load(fromByteOffset: offset, as: UInt8.self) > 128
        pixel.white.withLock {
            if let old = $0, old != white { SimulatorFrameTrace.event("match \(received)") }
            $0 = white
        }
    }

    private func exerciseTouch(_ serial: String, pixel: Pixel) async throws {
        for index in 0...30 {
            let previous = pixel.white.withLock { $0 }
            SimulatorFrameTrace.event("probe \(index) \(CACurrentMediaTime())")
            AndroidEmulatorInput.shared.send(serial: serial, .touch(x: 540, y: 1200, pressed: true, isDrag: false))
            do {
                try await Task.sleep(for: .milliseconds(55))
            } catch {
                AndroidEmulatorInput.shared.send(serial: serial, .touch(x: 540, y: 1200, pressed: false, isDrag: false))
                throw error
            }
            AndroidEmulatorInput.shared.send(serial: serial, .touch(x: 540, y: 1200, pressed: false, isDrag: false))
            try await Task.sleep(for: .milliseconds(180))
            #expect(pixel.white.withLock { $0 != previous })
        }
    }
}
