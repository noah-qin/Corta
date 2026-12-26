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
import CoreGraphics
import CoreVideo
import CortaIPC
import Foundation
import IOSurface
import Metal
import Synchronization
import Testing
@testable import Corta

extension SimctlManagerTests {
    @Test("SimulatorLifecycleTracker tracks Corta-owned UDIDs case-insensitively")
    @MainActor
    func tracksOwnedSimulators() {
        let tracker = SimulatorLifecycleTracker()
        tracker.markBootedByCorta(udid: "abc-123")
        #expect(tracker.isOwnedByCorta(udid: "ABC-123"))
        #expect(!tracker.isOwnedByCorta(udid: "OTHER"))
        let drained = tracker.drainOwnedUDIDs()
        #expect(drained == ["ABC-123"])
        #expect(!tracker.isOwnedByCorta(udid: "abc-123"))
        tracker.markBootedByCorta(udid: "def-456")
        tracker.markShutdown(udid: "DEF-456")
        #expect(!tracker.isOwnedByCorta(udid: "def-456"))
    }

    @Test("parseListAppsPlist sorts user apps before system apps and extracts metadata")
    func parsesListAppsPlist() throws {
        let plist: [String: Any] = [
            "com.apple.mobilesafari": [
                "ApplicationType": "System",
                "CFBundleDisplayName": "Safari",
                "CFBundleIdentifier": "com.apple.mobilesafari",
                "CFBundleShortVersionString": "27.0",
            ],
            "com.example.zeta": [
                "ApplicationType": "User",
                "CFBundleDisplayName": "Zeta",
                "CFBundleIdentifier": "com.example.zeta",
                "CFBundleShortVersionString": "1.2.3",
                "Path": "/tmp/Zeta.app",
            ],
            "com.example.alpha": [
                "ApplicationType": "User",
                "CFBundleName": "Alpha",
                "CFBundleIdentifier": "com.example.alpha",
                "CFBundleVersion": "42",
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let apps = try SimctlManager.parseListAppsPlist(data)
        #expect(apps.count == 3)
        #expect(apps[0].bundleID == "com.example.alpha")
        #expect(apps[0].name == "Alpha")
        #expect(apps[0].version == "42")
        #expect(apps[0].isSystem == false)
        #expect(apps[1].bundleID == "com.example.zeta")
        #expect(apps[1].version == "1.2.3")
        #expect(apps[2].bundleID == "com.apple.mobilesafari")
        #expect(apps[2].isSystem == true)
    }

    @Test("parseCoordinates validates ranges and rejects invalid text")
    func parsesCoordinates() {
        let valid = SimctlManager.parseCoordinates("37.3346, -122.0090")
        #expect(valid?.latitude == 37.3346)
        #expect(valid?.longitude == -122.0090)

        let spaced = SimctlManager.parseCoordinates("31.2304 121.4737")
        #expect(spaced?.latitude == 31.2304)
        #expect(spaced?.longitude == 121.4737)

        #expect(SimctlManager.parseCoordinates("95, 0") == nil)
        #expect(SimctlManager.parseCoordinates("0, 200") == nil)
        #expect(SimctlManager.parseCoordinates("invalid") == nil)
        #expect(SimctlManager.parseCoordinates("") == nil)
    }

    @Test("Metal texture format follows the IOSurface pixel format")
    func metalTextureFormatFollowsIOSurface() throws {
        let bgra = try #require(IOSurface(properties: [
            .width: 8,
            .height: 8,
            .bytesPerElement: 4,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ]))
        #expect(SimulatorMetalRenderer.textureFormat(for: bgra) == .bgra8Unorm)

        let rgba = try #require(IOSurface(properties: [
            .width: 8,
            .height: 8,
            .bytesPerElement: 4,
            .pixelFormat: kCVPixelFormatType_32RGBA,
        ]))
        #expect(SimulatorMetalRenderer.textureFormat(for: rgba) == .rgba8Unorm)
    }

    @Test("PhysicalOrientation parses devicectl output variants and rotates in 4-step cycles")
    func parsesAndRotatesPhysicalOrientation() {
        #expect(
            SimctlManager.PhysicalOrientation.parse(devicectlOutput: "New Device Orientation: landscapeRight")
                == .landscapeRight)
        #expect(
            SimctlManager.PhysicalOrientation.parse(
                devicectlOutput: "Current Device Non-flat Orientation: landscape left")
                == .landscapeLeft)
        #expect(
            SimctlManager.PhysicalOrientation.parse(
                devicectlOutput: "Current Device Orientation: portrait_upside_down")
                == .portraitUpsideDown)
        #expect(
            SimctlManager.PhysicalOrientation.parse(
                devicectlOutput: "Current Device Orientation: portrait")
                == .portrait)
        #expect(
            SimctlManager.PhysicalOrientation.parse(
                devicectlOutput: "Current Device Orientation: faceUp")
                == nil)
        #expect(
            SimctlManager.PhysicalOrientation.parse(
                devicectlOutput: "Current Device Orientation: landscape-right")
                == .landscapeRight)

        var clockwise = SimctlManager.PhysicalOrientation.portrait
        clockwise = clockwise.rotated(.right)
        #expect(clockwise == .landscapeRight)
        clockwise = clockwise.rotated(.right)
        #expect(clockwise == .portraitUpsideDown)
        clockwise = clockwise.rotated(.right)
        #expect(clockwise == .landscapeLeft)
        clockwise = clockwise.rotated(.right)
        #expect(clockwise == .portrait)

        var ccw = SimctlManager.PhysicalOrientation.portrait
        ccw = ccw.rotated(.left)
        #expect(ccw == .landscapeLeft)
        ccw = ccw.rotated(.left)
        #expect(ccw == .portraitUpsideDown)
        ccw = ccw.rotated(.left)
        #expect(ccw == .landscapeRight)
        ccw = ccw.rotated(.left)
        #expect(ccw == .portrait)
    }

    @Test("SimulatorMetalRenderer captures snapshot NSImage from attached IOSurface")
    func metalRendererCapturesSnapshotImage() throws {
        let surface = try #require(IOSurface(properties: [
            .width: 32,
            .height: 64,
            .bytesPerElement: 4,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ]))
        let renderer = SimulatorMetalRenderer()
        renderer.update(surface: surface)
        let image = try #require(renderer.captureCurrentSnapshotImage())
        #expect(image.size == NSSize(width: 32, height: 64))
    }
}
