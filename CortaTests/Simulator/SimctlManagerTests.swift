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
            SimctlManager.bundlePath(
                forDeviceTypeIdentifier: "com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4")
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
                    { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                        "bundlePath": "/tmp/i17.simdevicetype" }
                  ]
                },
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                  "name": "iOS 27.2",
                  "version": "27.2",
                  "isAvailable": true,
                  "supportedDeviceTypes": [
                    { "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                        "bundlePath": "/tmp/i18.simdevicetype" }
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
        #expect(runtimes[0].supportedDeviceTypeIdentifiers
            .contains("com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"))
        #expect(runtimes[1].version == "26.5")
    }
}
