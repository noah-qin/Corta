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
import QuartzCore
@preconcurrency import ScreenCaptureKit
import Synchronization
import Testing

@testable import Corta

extension SimulatorMotionTests {
    @MainActor @Test func switchingBeforeRotationReturnsDiscardsThePendingPose() async throws {
        let first = CortaIPCDevice(udid: UUID().uuidString, name: "A", runtime: "iOS", state: "Booted")
        let next = CortaIPCDevice(udid: UUID().uuidString, name: "B", runtime: "iOS", state: "Booted")
        let sidebar = SimulatorSidebarViewController()
        defer { sidebar.stop() }
        sidebar.model.device = first
        sidebar.model.hasLiveStream = true
        var panel = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        panel.integratedIDs = [1]
        panel.deviceOrientation = .portrait
        sidebar.model.activeIOSPanel = panel
        // Keep the main actor until selection changes so no command leaves
        // the process. Simulate an old callback and a reversal meanwhile.
        sidebar.rotateDevice(.right)
        let pending = try #require(sidebar.rotationTask)
        sidebar.applyDisplay(panel)
        #expect(sidebar.model.orientation == .landscapeRight)
        sidebar.rotateDevice(.left)
        #expect(sidebar.model.orientation == .portrait)
        sidebar.rotateDevice(.left)
        #expect(sidebar.model.orientation == .landscapeLeft)
        sidebar.selectDevice(next)
        sidebar.model.hidError = "B"
        await pending.value
        #expect(pending.isCancelled && !sidebar.isRotatingLocally)
        #expect(sidebar.model.orientation == .portrait && sidebar.model.rotationDegrees == 0)
        #expect(sidebar.model.device?.udid == next.udid && sidebar.model.hidError == "B")
    }

    /// Run on the Home Screen of a disposable Air. SpringBoard keeps its
    /// interface upright even when the simulator's physical pose changes.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_LOCAL_AIR"] != nil))
    func airRotateButton() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_LOCAL_AIR"])
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first {
            $0.udid == id && $0.name.hasPrefix("Corta-Isolated-Air-") && $0.state == "Booted"
        })
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(3))
        try #require(sidebar.model.hasLiveStream && window.occlusionState.contains(.visible))
        try #require(sidebar.screenStream?.confirmedPanel?.deviceOrientation == .portrait)
        let capture = try await Self.capture(window)
        let observer = OutlineObserver()
        let output = SCStream(filter: capture.0, configuration: capture.1, delegate: nil)
        try output.addStreamOutput(observer, type: .screen, sampleHandlerQueue: observer.queue)
        try await output.startCapture()
        do {
            try await Self.save(capture, name: "air-home")
            for count in [1, 1, 2] {
                try await checkAirTurn(sidebar, window: window, capture: capture, observer: observer, count: count)
            }
            if ProcessInfo.processInfo.environment["CORTA_TEST_AIR_DOCK"] == "1" {
                try await verifySafariTouch(sidebar, window: window, capture: capture)
            }
        } catch {
            try? await output.stopCapture()
            throw error
        }
        try await output.stopCapture()
        #expect(sidebar.model.orientation == .portrait)
    }

    @MainActor private func checkAirTurn(
        _ sidebar: SimulatorSidebarViewController, window: NSWindow, capture: Capture,
        observer: OutlineObserver, count: Int
    ) async throws {
        let stream = try #require(sidebar.screenStream)
        var target = try #require(stream.confirmedPanel?.deviceOrientation)
        let start = CACurrentMediaTime()
        for index in 0..<count {
            target = target.rotated(.right)
            try postAirTurn(to: window, index: index)
            try await Task.sleep(for: .milliseconds(85))
            #expect(sidebar.model.orientation == target)
        }
        if count == 1 { try await Self.save(capture, name: "air-mid-\(target)") }
        for _ in 0..<140 {
            if !sidebar.isRotatingLocally, stream.confirmedPanel?.deviceOrientation == target { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let duration = CACurrentMediaTime() - start
        try await Task.sleep(for: .milliseconds(450))
        try #require(window.occlusionState.contains(.visible) && sidebar.liveDisplayController.renderer.hasPresented)
        try #require(!sidebar.isRotatingLocally, "The rotation must settle before inspecting the result")
        let panel = try #require(stream.confirmedPanel)
        let samples = observer.samples.withLock { $0.filter { $0.time >= start } }
        let angled = samples.filter { abs($0.tilt) > capture.1.width / 6 }
        let first = angled.first.map { Int(($0.time - start) * 1000) } ?? -1
        print("Corta air local", count, target, sidebar.model.orientation, panel.deviceOrientation as Any,
              "panel", panel.orientation, "tilt-ms", first, "frames", angled.count, "confirmed", duration)
        let physical = await SimctlManager.currentOrientation(udid: stream.udid)
        #expect(physical == target)
        #expect(panel.deviceOrientation == target)
        #expect(sidebar.model.orientation == target)
        #expect(panel.orientation == SimctlManager.PhysicalOrientation.portrait.rawValue)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(angled.count >= 2)
            #expect(first >= 0 && first < 300)
        }
        try await Self.save(capture, name: "air-result-\(target)")
    }

    /// On the default 27.3 Air home screen the left dock icon is Safari.
    /// Its interface rotates to landscape while the Home Screen stays fixed.
    @MainActor private func verifySafariTouch(
        _ sidebar: SimulatorSidebarViewController, window: NSWindow, capture: Capture
    ) async throws {
        let stream = try #require(sidebar.screenStream)
        let touch = sidebar.model.onTouch
        var point: CGPoint?
        sidebar.model.onTouch = { location, phase in
            point = location
            touch?(location, phase)
        }
        defer { sidebar.model.onTouch = touch }
        let start = CACurrentMediaTime()
        sidebar.rotateDevice(.right)
        for _ in 0..<120 {
            if !sidebar.isRotatingLocally, stream.confirmedPanel?.deviceOrientation == .landscapeRight { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(sidebar.model.orientation == .landscapeRight)
        try await Task.sleep(for: .milliseconds(110))
        let elapsed = CACurrentMediaTime() - start
        try postClick(NSPoint(x: 76, y: 460), to: window, index: 5)
        for _ in 0..<120 {
            if stream.confirmedPanel?.orientation == SimctlManager.PhysicalOrientation.landscapeRight.rawValue { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Corta air touch", elapsed, point as Any, stream.confirmedPanel?.orientation as Any)
        // The guest can report landscape while the app is still fading in.
        try await Task.sleep(for: .seconds(2))
        try await Self.save(capture, name: "air-safari")
        let hit = try #require(point)
        #expect(abs(hit.x - 0.39) < 0.05 && abs(hit.y - 0.92) < 0.05)
        #expect(stream.confirmedPanel?.orientation == SimctlManager.PhysicalOrientation.landscapeRight.rawValue)
        sidebar.rotateDevice(.left)
        for _ in 0..<120 {
            if !sidebar.isRotatingLocally, stream.confirmedPanel?.deviceOrientation == .portrait { break }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor private func postAirTurn(to window: NSWindow, index: Int) throws {
        try postClick(NSPoint(x: window.frame.width / 2 + 51, y: 65), to: window, index: index)
    }

    @MainActor private func postClick(_ point: NSPoint, to window: NSWindow, index: Int) throws {
        // Only dispatch to the test process's own nonactivating panel.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: CACurrentMediaTime(),
                windowNumber: window.windowNumber, context: nil, eventNumber: index + 1,
                clickCount: 1, pressure: 1))
            NSApp.postEvent(event, atStart: false)
        }
    }
}
