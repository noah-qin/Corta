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
import Testing

@testable import Corta

@Suite("SimctlManager & SimulatorTempStorage")
struct SimctlManagerTests {
    private let sampleJSON = Data("""
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.watchOS-11-0": [
              { "udid": "WATCH-1", "name": "Apple Watch", "state": "Shutdown", "isAvailable": true }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-18-2": [
              { "udid": "OLD-16", "name": "iPhone 16", "state": "Shutdown", "isAvailable": true },
              { "udid": "UNAVAIL", "name": "iPhone 14", "state": "Shutdown", "isAvailable": false }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
              { "udid": "NEW-16", "name": "iPhone 16", "state": "Shutdown", "isAvailable": true },
              { "udid": "BOOTED-PRO", "name": "iPhone 16 Pro", "state": "Booted", "isAvailable": true }
            ]
          }
        }
        """.utf8)

    @Test("parseDevicesJSON keeps available iOS runtimes and sorts booted then runtime desc")
    func parsesAndSortsDevices() throws {
        let devices = try SimctlManager.parseDevicesJSON(sampleJSON)
        #expect(devices.count == 3)
        #expect(devices[0].udid == "BOOTED-PRO")
        #expect(devices[0].runtime == "iOS 26.0")
        #expect(devices[1].udid == "NEW-16")
        #expect(devices[2].udid == "OLD-16")
    }

    @Test("resolveDevice handles UDID, latest runtime preference, booted default, and missing errors")
    func resolvesDevices() throws {
        let devices = try SimctlManager.parseDevicesJSON(sampleJSON)

        #expect(try SimctlManager.resolveDevice(from: devices, device: nil, udid: "OLD-16").udid == "OLD-16")
        #expect(try SimctlManager.resolveDevice(from: devices, device: "iPhone 16", udid: nil).udid == "NEW-16")
        #expect(try SimctlManager.resolveDevice(from: devices, device: nil, udid: nil).udid == "BOOTED-PRO")

        let tied = [
            CortaIPCDevice(udid: "A", name: "iPhone 16", runtime: "iOS 26.0", state: "Shutdown"),
            CortaIPCDevice(udid: "B", name: "iPhone 16", runtime: "iOS 26.0", state: "Shutdown"),
        ]
        #expect(throws: CortaIPCError.self) {
            _ = try SimctlManager.resolveDevice(from: tied, device: "iPhone 16", udid: nil)
        }
        #expect(throws: CortaIPCError.self) {
            _ = try SimctlManager.resolveDevice(from: devices, device: "Nonexistent", udid: nil)
        }
    }

    @Test("validateOutputPath blocks symlinks, directories, and sensitive paths")
    func validatesOutputPaths() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-sim-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let validURL = home.appendingPathComponent("shot.png")
        let validated = try SimulatorTempStorage.validateOutputPath(
            validURL.path, homeDirectory: home, temporaryDirectory: home.path)
        #expect(validated.lastPathComponent == "shot.png")

        let symlinkURL = home.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: validURL)
        #expect(throws: CortaIPCError.self) {
            _ = try SimulatorTempStorage.validateOutputPath(
                symlinkURL.path, homeDirectory: home, temporaryDirectory: home.path)
        }
        #expect(throws: CortaIPCError.self) {
            _ = try SimulatorTempStorage.validateOutputPath(
                home.path, homeDirectory: home, temporaryDirectory: home.path)
        }
        #expect(throws: CortaIPCError.self) {
            _ = try SimulatorTempStorage.validateOutputPath(
                home.appendingPathComponent(".zshrc").path,
                homeDirectory: home, temporaryDirectory: home.path)
        }
        let sshDir = home.appendingPathComponent(".ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true)
        #expect(throws: CortaIPCError.self) {
            _ = try SimulatorTempStorage.validateOutputPath(
                sshDir.appendingPathComponent("out.png").path,
                homeDirectory: home, temporaryDirectory: home.path)
        }
    }

    @Test("unique temp screenshot URL lives inside private 0700 dir and cleanUpCurrentRun deletes it")
    func tempScreenshotCleanup() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-sim-base-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let storage = SimulatorTempStorage(baseDirectory: base.path)
        let url = try storage.makeUniqueScreenshotURL()
        let dir = url.deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: dir.path))
        storage.cleanUpCurrentRun()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test("SimulatorHIDBridge normalizes both 0...1 and pixel coordinates safely")
    func normalizesTouchCoordinates() {
        let size = CGSize(width: 400, height: 800)
        #expect(SimulatorHIDBridge.normalize(x: 0.5, y: 0.25, screenSize: size) == CGPoint(x: 0.5, y: 0.25))
        #expect(SimulatorHIDBridge.normalize(x: 200, y: 400, screenSize: size) == CGPoint(x: 0.5, y: 0.5))
        #expect(SimulatorHIDBridge.normalize(x: -10, y: 2000, screenSize: size) == CGPoint(x: 0, y: 1))
    }

    @Test("parseDeviceTypesJSON keeps iPhone and iPad types and caches bundle paths")
    func parsesDeviceTypes() throws {
        let json = Data("""
            {
              "devicetypes": [
                {
                  "name": "iPhone 18 Pro",
                  "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                  "productFamily": "iPhone",
                  "bundlePath": "/tmp/fake-iphone18.simdevicetype"
                },
                {
                  "name": "iPad Air 11-inch (M4)",
                  "identifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4",
                  "productFamily": "iPad",
                  "bundlePath": "/tmp/fake-ipad-air.simdevicetype"
                },
                {
                  "name": "Apple Watch Series 11",
                  "identifier": "com.apple.CoreSimulator.SimDeviceType.Apple-Watch-Series-11",
                  "productFamily": "Apple Watch",
                  "bundlePath": "/tmp/fake-watch.simdevicetype"
                }
              ]
            }
            """.utf8)
        let types = try SimctlManager.parseDeviceTypesJSON(json)
        #expect(types.count == 2)
        #expect(types[0].productFamily == "iPhone")
        #expect(types[1].productFamily == "iPad")
        #expect(
            SimctlManager.bundlePath(forDeviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4")
                == "/tmp/fake-ipad-air.simdevicetype")
    }

    @Test("parseRuntimesJSON keeps available iOS runtimes sorted newest first")
    func parsesRuntimes() throws {
        let json = Data("""
            {
              "runtimes": [
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-5",
                  "name": "iOS 26.5",
                  "version": "26.5",
                  "isAvailable": true,
                  "supportedDeviceTypes": [
                    { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17", "bundlePath": "/tmp/i17.simdevicetype" }
                  ]
                },
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                  "name": "iOS 27.2",
                  "version": "27.2",
                  "isAvailable": true,
                  "supportedDeviceTypes": [
                    { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro", "bundlePath": "/tmp/i18.simdevicetype" }
                  ]
                },
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.watchOS-26-0",
                  "name": "watchOS 26.0",
                  "version": "26.0",
                  "isAvailable": true,
                  "supportedDeviceTypes": []
                },
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-25-0",
                  "name": "iOS 25.0",
                  "version": "25.0",
                  "isAvailable": false,
                  "supportedDeviceTypes": []
                }
              ]
            }
            """.utf8)
        let runtimes = try SimctlManager.parseRuntimesJSON(json)
        #expect(runtimes.count == 2)
        #expect(runtimes[0].version == "27.2")
        #expect(runtimes[0].supportedDeviceTypeIdentifiers.contains("com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"))
        #expect(runtimes[1].version == "26.5")
    }

    @Test("SimulatorDeviceChrome parses phone and tablet chrome metadata without hardcoded models")
    func parsesUniversalChromeProfiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-chrome-\(UUID().uuidString)", isDirectory: true)
        let resources = tempDir.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tabletChromeJSON = Data("""
            {
              "images": {
                "sizing": { "leftWidth": 59, "rightWidth": 59, "topHeight": 59, "bottomHeight": 59 },
                "devicePadding": { "top": 10, "left": 0, "bottom": 0, "right": 10 }
              },
              "inputs": [
                {
                  "name": "volume-up",
                  "accessibilityTitle": "Volume Up",
                  "usagePage": 12,
                  "usage": 233,
                  "image": "VolBTN",
                  "onTop": false,
                  "anchor": "right",
                  "align": "leading",
                  "offsets": { "normal": { "x": -8, "y": 120 } }
                },
                {
                  "name": "power",
                  "accessibilityTitle": "Sleep/Wake",
                  "usagePage": 12,
                  "usage": 48,
                  "image": "PowerBTN",
                  "onTop": false,
                  "anchor": "top",
                  "align": "trailing",
                  "offsets": { "normal": { "x": -84, "y": 8 } }
                },
                {
                  "name": "home",
                  "accessibilityTitle": "Home",
                  "usagePage": 12,
                  "usage": 64,
                  "onTop": true,
                  "anchor": "bottom",
                  "align": "center",
                  "offsets": { "normal": { "x": 0, "y": -60 } }
                }
              ]
            }
            """.utf8)
        try tabletChromeJSON.write(to: resources.appendingPathComponent("chrome.json"))
        try Data("%PDF-1.4\n/MediaBox [0 0 14 52]\n".utf8)
            .write(to: resources.appendingPathComponent("VolBTN.pdf"))
        try Data("%PDF-1.4\n/MediaBox [0 0 63 14]\n".utf8)
            .write(to: resources.appendingPathComponent("PowerBTN.pdf"))

        let tabletProfilePlist = try PropertyListSerialization.data(
            fromPropertyList: ["supportedProductFamilyIDs": [2, 1]],
            format: .xml,
            options: 0)
        let tabletCapsPlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "capabilities": [
                    "displays": [[
                        "screenID": "primary",
                        "width": 1640,
                        "height": 2360,
                        "scale": 2.0,
                        "cornerRadiusUL": 18.0,
                    ]]
                ]
            ],
            format: .xml,
            options: 0)

        let tablet = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: tabletCapsPlist,
            profilePlistData: tabletProfilePlist,
            chromeBundleURL: tempDir))
        #expect(tablet.isTablet == true)
        #expect(tablet.logicalScreenSize == CGSize(width: 820, height: 1180))
        #expect(tablet.screenCornerRadiusPoints == 18)
        #expect(tablet.buttons.count == 2)
        #expect(tablet.buttons[0].edge == .right)
        #expect(tablet.buttons[0].lengthPoints == 52)
        #expect(tablet.buttons[1].edge == .top)
        #expect(tablet.buttons[1].alignment == .trailing)
        #expect(tablet.buttons[1].lengthPoints == 63)

        let phoneProfilePlist = try PropertyListSerialization.data(
            fromPropertyList: ["supportedProductFamilyIDs": [1]],
            format: .xml,
            options: 0)
        let phoneFallback = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: nil,
            profilePlistData: phoneProfilePlist,
            chromeBundleURL: nil))
        #expect(phoneFallback.isTablet == false)
        #expect(phoneFallback.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(phoneFallback.buttons.contains { $0.id == "power" && $0.edge == .right })
    }

    @Test("SimulatorDeviceChrome loads installed DeviceKit metadata for iPhone 18 Pro")
    func loadsInstalledChromeMetadataForIPhone18Pro() throws {
        let deviceType = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone 18 Pro.simdevicetype"
        let chrome = "/Library/Developer/DeviceKit/Chrome/phone11.devicechrome"
        try #require(FileManager.default.fileExists(atPath: deviceType))
        try #require(FileManager.default.fileExists(atPath: chrome))

        let resources = URL(fileURLWithPath: deviceType).appendingPathComponent("Contents/Resources")
        let capabilities = try Data(contentsOf: resources.appendingPathComponent("capabilities.plist"))
        let profile = try Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        let parsed = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities,
            profilePlistData: profile,
            chromeBundleURL: URL(fileURLWithPath: chrome),
            deviceResourcesURL: resources))

        #expect(parsed.logicalScreenSize == CGSize(width: 402, height: 874))
        #expect(parsed.displays.count == 1)
        let primary = parsed.display(matching: CGSize(width: 1206, height: 2622))
        #expect(primary.cornerRadii == .uniform(62))
        #expect(primary.buttons.contains { $0.id == "action" && $0.usagePage == 11 && $0.usage == 45 })
        #expect(primary.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(primary.buttons.contains { $0.id == "power" && $0.edge == .right })
        #expect(!primary.buttons.contains { $0.id.lowercased().contains("camera") })
    }

    @Test("SimulatorDeviceChrome parses multi-display iPhone Duo and matches active screen")
    func parsesIPhoneDuoMultiDisplay() throws {
        let deviceType = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone Duo.simdevicetype"
        try #require(FileManager.default.fileExists(atPath: deviceType))

        let resources = URL(fileURLWithPath: deviceType).appendingPathComponent("Contents/Resources")
        let capabilities = try Data(contentsOf: resources.appendingPathComponent("capabilities.plist"))
        let profile = try Data(contentsOf: resources.appendingPathComponent("profile.plist"))
        let parsed = try #require(SimulatorDeviceChrome.parseProfile(
            capabilitiesPlistData: capabilities,
            profilePlistData: profile,
            chromeBundleURL: nil,
            deviceResourcesURL: resources))

        #expect(parsed.displays.count == 2)

        let outer = parsed.display(matching: CGSize(width: 1398, height: 2034))
        #expect(outer.logicalSize == CGSize(width: 466, height: 678))
        #expect(outer.cornerRadii.topLeading == 8)
        #expect(outer.cornerRadii.bottomLeading == 8)
        #expect(outer.cornerRadii.topTrailing == 59)
        #expect(outer.cornerRadii.bottomTrailing == 59)
        #expect(outer.buttons.contains { $0.id == "volume-up" && $0.edge == .top })
        #expect(outer.buttons.contains { $0.id == "power" && $0.edge == .right })

        let inner = parsed.display(matching: CGSize(width: 2007, height: 2853))
        #expect(inner.logicalSize == CGSize(width: 669, height: 951))
        #expect(inner.cornerRadii == .uniform(55))
        #expect(inner.buttons.contains { $0.id == "volume-up" && $0.edge == .left })
        #expect(inner.buttons.contains { $0.id == "power" && $0.edge == .top })
    }

    @Test("SimulatorDTUHIDClient detects all four edges and interior touches")
    func detectsDTUHIDEdges() {
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.5)) == 0)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.02)) == 1)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.02, y: 0.5)) == 2)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.98)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 1.0)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.98, y: 0.5)) == 4)
        // Corner tie-break picks the closest edge.
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.04, y: 0.99)) == 3)
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.01, y: 0.95)) == 2)
        // Just beyond threshold is treated as interior.
        #expect(SimulatorDTUHIDClient.detectEdge(for: CGPoint(x: 0.5, y: 0.92)) == 0)
    }

    @Test("SimulatorDeviceStageLayout fits rotated iPad Pro at full landscape size without scaling")
    func stageLayoutFitsLandscapeIPadPro() {
        let display = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1668, height: 2420),
            logicalSize: CGSize(width: 834, height: 1210),
            cornerRadii: .uniform(30),
            bezelRatio: 0.026,
            buttons: SimulatorDeviceChromeProfile.fallbackButtons(isTablet: true))

        let portrait = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1668, height: 2420),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: false,
            isTablet: true,
            display: display)
        #expect(portrait.outerSize.width <= 308 - portrait.edgePadding * 2 + 0.5)
        #expect(portrait.outerSize.height <= 700 - portrait.edgePadding * 2 + 0.5)
        #expect(portrait.hasHardwareButtons == true)

        let landscape = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1668, height: 2420),
            availableSize: CGSize(width: 620, height: 700),
            isTurned: true,
            isAndroid: false,
            isTablet: true,
            display: display)
        // Rotated chassis: outer height is horizontal span, outer width is vertical span.
        #expect(landscape.outerSize.height <= 620 - landscape.edgePadding * 2 + 0.5)
        #expect(landscape.outerSize.width <= 700 - landscape.edgePadding * 2 + 0.5)
        // Landscape screen fills the wider panel natively rather than staying portrait-capped.
        #expect(landscape.screenSize.height > portrait.screenSize.height * 1.3)
        let aspect = landscape.screenSize.width / landscape.screenSize.height
        #expect(abs(aspect - (1668.0 / 2420.0)) < 0.002)
    }

    @Test("SimulatorDeviceStageLayout preserves asymmetric iPhone Duo corners and concentric bezel")
    func stageLayoutAsymmetricIPhoneDuoCorners() {
        let outerDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1398, height: 2034),
            logicalSize: CGSize(width: 466, height: 678),
            cornerRadii: SimulatorCornerRadii(
                topLeading: 8,
                topTrailing: 59,
                bottomLeading: 8,
                bottomTrailing: 59),
            bezelRatio: 0.028,
            buttons: SimulatorDeviceChromeProfile.fallbackButtons(isTablet: false))

        let layout = SimulatorDeviceStageLayout(
            panelAspectSize: outerDisplay.pixelSize,
            availableSize: CGSize(width: 320, height: 720),
            isTurned: false,
            isAndroid: false,
            isTablet: false,
            display: outerDisplay)

        #expect(layout.screenCornerRadii.topLeading < layout.screenCornerRadii.topTrailing)
        #expect(abs(layout.outerCornerRadii.topLeading - (layout.screenCornerRadii.topLeading + layout.bezel)) < 0.001)
        #expect(abs(layout.outerCornerRadii.topTrailing - (layout.screenCornerRadii.topTrailing + layout.bezel)) < 0.001)
        #expect(layout.outerCornerRadii.bottomLeading == layout.outerCornerRadii.topLeading)
        #expect(layout.outerCornerRadii.bottomTrailing == layout.outerCornerRadii.topTrailing)
    }

    @Test("SimulatorDeviceStageLayout renders Android full-bleed without hardware buttons")
    func stageLayoutAndroidNoButtonsFullCoverage() {
        let phoneDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1080, height: 2400),
            logicalSize: CGSize(width: 411, height: 914),
            cornerRadii: .zero,
            bezelRatio: 0.028,
            buttons: [])

        let phone = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1080, height: 2400),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: false,
            display: phoneDisplay)
        #expect(phone.hasHardwareButtons == false)
        #expect(phone.outerSize.width <= 308 - phone.edgePadding * 2 + 0.5)
        #expect(phone.outerSize.height <= 700 - phone.edgePadding * 2 + 0.5)
        #expect(phone.screenCornerRadii.topLeading >= 15)
        #expect(phone.screenCornerRadii.topLeading <= 21)
        #expect(abs((phone.screenSize.width / phone.screenSize.height) - (1080.0 / 2400.0)) < 0.002)

        let pixelDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 1344, height: 2992),
            logicalSize: CGSize(width: 448, height: 997),
            cornerRadii: .zero,
            bezelRatio: 0.028,
            buttons: [])
        let pixel = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 1344, height: 2992),
            availableSize: CGSize(width: 308, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: false,
            display: pixelDisplay,
            androidCornerRadiiPixels: .uniform(153),
            androidPanelSize: CGSize(width: 1344, height: 2992))
        let expectedPixelRadius = (153.0 / 1344.0) * 1.12 * pixel.screenSize.width
        #expect(abs(pixel.screenCornerRadii.topLeading - expectedPixelRadius) < 0.05)
        #expect(abs(pixel.outerCornerRadii.topLeading - (pixel.screenCornerRadii.topLeading + pixel.bezel)) < 0.001)

        let tabletDisplay = SimulatorDisplaySpec(
            screenID: 1,
            pixelSize: CGSize(width: 2560, height: 1600),
            logicalSize: CGSize(width: 1280, height: 800),
            cornerRadii: .zero,
            bezelRatio: 0.024,
            buttons: [])
        let tablet = SimulatorDeviceStageLayout(
            panelAspectSize: CGSize(width: 2560, height: 1600),
            availableSize: CGSize(width: 520, height: 700),
            isTurned: false,
            isAndroid: true,
            isTablet: true,
            display: tabletDisplay)
        #expect(tablet.hasHardwareButtons == false)
        #expect(tablet.outerSize.width <= 520 - tablet.edgePadding * 2 + 0.5)
        #expect(tablet.outerSize.height <= 700 - tablet.edgePadding * 2 + 0.5)
        #expect(tablet.screenSize.width > tablet.screenSize.height)
        #expect(abs((tablet.screenSize.width / tablet.screenSize.height) - (2560.0 / 1600.0)) < 0.002)
    }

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

        var cw = SimctlManager.PhysicalOrientation.portrait
        cw = cw.rotated(.right)
        #expect(cw == .landscapeRight)
        cw = cw.rotated(.right)
        #expect(cw == .portraitUpsideDown)
        cw = cw.rotated(.right)
        #expect(cw == .landscapeLeft)
        cw = cw.rotated(.right)
        #expect(cw == .portrait)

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
