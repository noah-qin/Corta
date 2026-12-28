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
    @MainActor @Test func androidTurnsThroughTheShortestArcAndFitsTheViewport() {
        #expect(SimulatorPreviewTurn.delta(from: .portrait, to: .landscapeLeft) == -90)
        #expect(SimulatorPreviewTurn.delta(from: .portraitUpsideDown, to: .landscapeLeft) == 90)
        #expect(SimulatorPreviewTurn.delta(from: .landscapeRight, to: .portrait) == -90)
        #expect(SimulatorPreviewTurn.delta(from: .landscapeRight, to: .landscapeRight) == 0)
        let device = CGSize(width: 630, height: 298)
        let viewport = CGSize(width: 630, height: 680)
        for degrees in 0...90 {
            let turn = SimulatorPreviewTurn(
                angle: Double(degrees), destination: 90, device: device, viewport: viewport)
            let radians = turn.residual * .pi / 180
            let width = device.width * abs(cos(radians)) + device.height * abs(sin(radians))
            let height = device.height * abs(cos(radians)) + device.width * abs(sin(radians))
            #expect(width * turn.scale <= viewport.width + 0.01)
            #expect(height * turn.scale <= viewport.height + 0.01)
            if degrees == 90 { #expect(turn.scale == 1 && turn.residual == 0) }
        }
    }

    @MainActor @Test func livePhoneFitsWhileTurningBackFromLandscape() {
        for viewport in [CGSize(width: 310, height: 680), CGSize(width: 660, height: 690)] {
            for target in [-90, 0, 90, 180, 270, 360] {
                let ratio = 2.17
                let height = target.isMultiple(of: 180) ? min(viewport.height, viewport.width * ratio) : viewport.width
                let device = CGSize(width: height / ratio, height: height)
                for degrees in (target - 90)...(target + 90) {
                    let turn = SimulatorPreviewTurn(
                        angle: Double(degrees), destination: Double(target), device: device,
                        viewport: viewport, rotatesSurface: true)
                    let radians = turn.rotation * .pi / 180
                    let width = device.width * abs(cos(radians)) + device.height * abs(sin(radians))
                    let height = device.height * abs(cos(radians)) + device.width * abs(sin(radians))
                    #expect(width * turn.scale <= viewport.width + 0.01)
                    #expect(height * turn.scale <= viewport.height + 0.01)
                    if degrees == target { #expect(turn.scale == 1 && turn.rotation == Double(target)) }
                }
            }
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_ROTATE_AIR"] != nil))
    func airExternalRotation() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_ROTATE_AIR"])
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first {
            $0.udid == id && $0.name.hasPrefix("Corta-Isolated-Air-") && $0.state == "Booted"
        })
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(3))
        let stream = try #require(sidebar.screenStream)
        try #require(stream.confirmedPanel?.orientation == SimctlManager.PhysicalOrientation.portrait.rawValue)
        var landscape: SimulatorIntegratedPanel?
        for direction in [SimctlManager.RotationDirection.right, .left] {
            let prior = sidebar.model.orientation
            let paused = direction == .left
            if paused { sidebar.changeVisibility(visible: false) }
            let start = CACurrentMediaTime()
            let result = try await SimctlManager.rotate(udid: id, direction: direction)
            try await Task.sleep(for: .milliseconds(400))
            if paused { sidebar.changeVisibility(visible: true) }
            for _ in 0..<60 {
                if sidebar.model.orientation != prior { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let elapsed = CACurrentMediaTime() - start
            let current = try await SimulatorIntegratedPanel.confirmed(udid: id)
            print("Corta air", direction, result as Any, current.deviceOrientation as Any,
                  current.orientation, sidebar.model.orientation, elapsed)
            #expect(sidebar.model.orientation != prior)
            #expect(sidebar.model.orientation.rawValue == current.orientation)
            #expect(stream.confirmedPanel?.orientation == current.orientation)
            if !paused { landscape = current }
        }

        let stale = try #require(landscape)
        try await checkReactivation(sidebar, window: window, stale: stale)
    }

    // The guest is upright while the stream still holds the previous panel.
    @MainActor private func checkReactivation(
        _ sidebar: SimulatorSidebarViewController, window: NSWindow, stale: SimulatorIntegratedPanel
    ) async throws {
        let stream = try #require(sidebar.screenStream)
        stream.selectPanel(stale)
        for _ in 0..<50 {
            if sidebar.model.orientation == .landscapeRight { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(sidebar.model.orientation == .landscapeRight)
        try await Task.sleep(for: .milliseconds(300))
        let capture = try await Self.capture(window)
        try await Self.save(capture, name: "air-stale")
        let start = CACurrentMediaTime()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        for _ in 0..<100 {
            if sidebar.model.orientation == .portrait { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Corta air refocus", sidebar.model.orientation, CACurrentMediaTime() - start)
        #expect(sidebar.model.orientation == .portrait)
        #expect(sidebar.model.rotationDegrees.truncatingRemainder(dividingBy: 360) == 0)
        #expect(stream.confirmedPanel?.orientation == SimctlManager.PhysicalOrientation.portrait.rawValue)
        try await Task.sleep(for: .milliseconds(400))
        try await Self.save(capture, name: "air-restored")
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_ROTATE_PIXEL"] == "1"))
    func pixelRotation() async throws {
        let id = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Pixel_10")
        let devices = await AndroidEmulatorManager.listDevices()
        let device = try #require(devices.first { $0.udid == id && $0.state == "Booted" })
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(4))
        try #require(sidebar.model.hasLiveStream && window.occlusionState.contains(.visible))
        let capture = try await Self.capture(window)
        let observer = OutlineObserver()
        let stream = SCStream(filter: capture.0, configuration: capture.1, delegate: nil)
        try stream.addStreamOutput(observer, type: .screen, sampleHandlerQueue: observer.queue)
        try await stream.startCapture()
        do {
            for direction in [SimctlManager.RotationDirection.right, .left] {
                let before = try #require(sidebar.model.androidDisplay.orientation)
                let angle = sidebar.model.androidTurnDegrees
                let start = CACurrentMediaTime()
                sidebar.rotateDevice(direction)
                for _ in 0..<80 {
                    if sidebar.model.androidTurnDegrees != angle { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                try await Task.sleep(for: .milliseconds(135))
                try await Self.save(capture, name: "pixel-mid-\(direction)")
                try await Task.sleep(for: .seconds(1))
                let samples = observer.samples.withLock { $0.filter { $0.time >= start } }
                let values = samples.map { "\(Int(($0.time - start) * 1000))=\($0.width)x\($0.height)/\($0.tilt)" }
                let after = try #require(sidebar.model.androidDisplay.orientation)
                print("Corta rotation", before, after, sidebar.model.androidTurnDegrees, values.joined(separator: ","))
                #expect(after == before.rotated(direction))
                #expect(abs(sidebar.model.androidTurnDegrees - angle) == 90)
                #expect(Set(samples.map { $0.width / 16 }).count >= 4)
                #expect(Set(samples.map { $0.height / 16 }).count >= 4)
                #expect(samples.filter { $0.tilt > capture.1.width / 6 }.count >= 2)
                try await Self.save(capture, name: "pixel-turn-\(direction)")
            }
        } catch {
            try? await stream.stopCapture()
            throw error
        }
        try await stream.stopCapture()
    }
}
