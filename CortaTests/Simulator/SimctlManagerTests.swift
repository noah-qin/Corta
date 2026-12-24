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
        #expect(tablet.buttons.count == 3)
        #expect(tablet.buttons[0].edge == .right)
        #expect(tablet.buttons[0].lengthPoints == 52)
        #expect(tablet.buttons[1].edge == .top)
        #expect(tablet.buttons[1].alignment == .trailing)
        #expect(tablet.buttons[1].lengthPoints == 63)
        #expect(tablet.buttons[2].id == "home")
        #expect(tablet.buttons[2].drawsOnTop == true)
        #expect(tablet.officialAppleChrome == nil)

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

    @Test("SimulatorDeviceChrome loads installed Apple DeviceKit chrome for iPhone 18 Pro")
    func loadsInstalledAppleChromeForIPhone18Pro() throws {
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

        let apple = try #require(parsed.officialAppleChrome)
        #expect(parsed.logicalScreenSize == CGSize(width: 402, height: 874))
        #expect(apple.canvasSize == CGSize(width: 436, height: 908))
        #expect(abs(apple.screenRect.minX - 17) < 0.01)
        #expect(abs(apple.screenRect.minY - 17) < 0.01)
        #expect(apple.screenRect.size == CGSize(width: 402, height: 874))
        #expect(apple.compositePDFPath?.hasSuffix("PhoneComposite.pdf") == true)
        #expect(apple.framebufferMaskPath?.hasSuffix(".pdf") == true)
        #expect(parsed.buttons.contains { $0.id == "action" && $0.usagePage == 11 && $0.usage == 45 })
        #expect(parsed.buttons.contains { $0.id == "volume-up" && $0.canvasOrigin != nil })
        #expect(parsed.buttons.contains { $0.id == "power" && $0.edge == .right })
        #expect(!parsed.buttons.contains { $0.id.lowercased().contains("camera") })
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
}
