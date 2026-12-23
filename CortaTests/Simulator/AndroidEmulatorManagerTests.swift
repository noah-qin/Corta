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
import Foundation
import Testing

@testable import Corta

@Suite("AndroidEmulatorManager & AnnexBNALParser")
struct AndroidEmulatorManagerTests {
    @Test("parseIniProperties parses key-value pairs and ignores comments")
    func parsesIniProperties() {
        let ini = """
            # AVD config
            AvdId=Medium_Phone_API_37.0
            hw.lcd.width = 1080
            ; another comment
            hw.lcd.height=2400
            avd.ini.displayname=Medium Phone API 37.0
            """
        let props = AndroidEmulatorManager.parseIniProperties(ini)
        #expect(props["AvdId"] == "Medium_Phone_API_37.0")
        #expect(props["hw.lcd.width"] == "1080")
        #expect(props["hw.lcd.height"] == "2400")
        #expect(props["avd.ini.displayname"] == "Medium Phone API 37.0")
        #expect(props.count == 4)
    }

    @Test("parseADBDevicesOutput keeps emulator serials and states")
    func parsesADBDevices() {
        let raw = """
            List of devices attached
            emulator-5554\tdevice
            emulator-5556\toffline
            R5CX1234567\tdevice

            """
        let devices = AndroidEmulatorManager.parseADBDevicesOutput(raw)
        #expect(devices.count == 2)
        #expect(devices[0].serial == "emulator-5554")
        #expect(devices[0].state == "device")
        #expect(devices[1].serial == "emulator-5556")
        #expect(devices[1].state == "offline")
    }

    @Test("parseAAPT2Badging extracts package name and launchable activity")
    func parsesAAPT2Badging() throws {
        let badging = """
            package: name='com.example.demo' versionCode='12' versionName='1.2'
            sdkVersion:'26'
            launchable-activity: name='com.example.demo.MainActivity'  label='Demo'
            """
        let parsed = try #require(AndroidEmulatorManager.parseAAPT2Badging(badging))
        #expect(parsed.packageName == "com.example.demo")
        #expect(parsed.launchableActivity == "com.example.demo.MainActivity")
    }

    @Test("parsePackagesOutput builds sorted app entries")
    func parsesPackages() {
        let raw = """
            package:com.example.zeta
            package:com.example.alpha
            """
        let apps = AndroidEmulatorManager.parsePackagesOutput(raw, isSystem: false)
        #expect(apps.count == 2)
        #expect(apps[0].bundleID == "com.example.alpha")
        #expect(apps[0].name == "alpha")
        #expect(apps[0].isSystem == false)
        #expect(apps[1].bundleID == "com.example.zeta")
    }

    @Test("formatGeoFixCommand puts longitude before latitude with POSIX decimal separator")
    func formatsGeoFixOrder() {
        let args = AndroidEmulatorManager.formatGeoFixCommand(latitude: 37.3346, longitude: -122.0090)
        #expect(args == ["emu", "geo", "fix", "-122.009000", "37.334600"])
    }

    @Test("sanitizeAVDIdentifier normalizes unsafe characters cleanly")
    func sanitizesAVDNames() {
        #expect(AndroidEmulatorManager.sanitizeAVDIdentifier("Pixel 9 Pro!") == "Pixel_9_Pro")
        #expect(AndroidEmulatorManager.sanitizeAVDIdentifier("   ") == "Corta_AVD")
        #expect(AndroidEmulatorManager.sanitizeAVDIdentifier("My-AVD.37") == "My-AVD.37")
    }

    @Test("AnnexBNALParser splits 3-byte and 4-byte start codes across chunk boundaries")
    func parsesAnnexBChunks() {
        var parser = AnnexBNALParser()
        let sps = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E])
        let pps = Data([0x00, 0x00, 0x01, 0x68, 0xCE, 0x38, 0x80])
        let idr = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x00])
        let sentinel = Data([0x00, 0x00, 0x00, 0x01, 0x41, 0x01])

        let stream = sps + pps + idr + sentinel
        var collected: [Data] = []
        // Feed in 3-byte fragments to stress boundary splitting.
        var offset = 0
        while offset < stream.count {
            let end = min(stream.count, offset + 3)
            collected.append(contentsOf: parser.append(Data(stream[offset..<end])))
            offset = end
        }
        #expect(collected.count == 3)
        #expect(collected[0] == Data([0x67, 0x42, 0x00, 0x1E]))
        #expect(collected[1] == Data([0x68, 0xCE, 0x38, 0x80]))
        #expect(collected[2] == Data([0x65, 0x88, 0x84, 0x00]))
    }

    @Test("createAVD and deleteAVD leave zero residue in temp directory")
    func createAndDeleteAVD() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-avd-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let image = AndroidSystemImage(
            apiLevel: "37.0",
            tag: "google_apis_playstore",
            abi: "arm64-v8a",
            relativeSysdir: "system-images/android-37.0/google_apis_playstore/arm64-v8a/")
        let udid = try await AndroidEmulatorManager.createAVD(
            name: "Test Phone",
            preset: AndroidDevicePreset.presets[0],
            systemImage: image,
            avdRootOverride: tempRoot)
        #expect(udid == "android:Test_Phone")
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Test_Phone.ini").path))
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Test_Phone.avd/config.ini").path))

        try await AndroidEmulatorManager.deleteAVD(udid: udid, avdRootOverride: tempRoot)
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Test_Phone.ini").path))
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Test_Phone.avd").path))
    }

    @Test("AndroidScreenStream aligns dimensions to multiples of 16 while preserving aspect ratio")
    func alignsStreamSize() {
        #expect(AndroidScreenStream.alignedStreamSize(CGSize(width: 1080, height: 2400)) == CGSize(width: 576, height: 1280))
        #expect(AndroidScreenStream.alignedStreamSize(CGSize(width: 1344, height: 2992)) == CGSize(width: 496, height: 1104))
        #expect(AndroidScreenStream.alignedStreamSize(CGSize(width: 2560, height: 1600)) == CGSize(width: 1280, height: 800))
        #expect(AndroidScreenStream.alignedStreamSize(.zero) == .zero)
    }

    @Test("SimulatorDeviceChrome parses portrait Pixel and landscape Pixel Tablet official skin layouts")
    func parsesOfficialAndroidSkinLayout() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("corta-skin-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }
        try Data().write(to: tempDir.appendingPathComponent("back.webp"))
        try Data().write(to: tempDir.appendingPathComponent("mask.webp"))

        let pixelLayout = """
            parts {
              device {
                display {
                  width 1344
                  height 2992
                  x 0
                  y 0
                  corner_radius 108
                }
              }
              portrait {
                background {
                  image back.webp
                }
                foreground {
                  mask mask.webp
                  cutout hole
                }
              }
            }
            layouts {
              portrait {
                width 1466
                height 3101
                event EV_SW:0:1
                part1 {
                  name portrait
                  x 0
                  y 0
                }
                part2 {
                  name device
                  x 60
                  y 55
                }
              }
            }
            """
        let pixelSkin = try #require(SimulatorDeviceChrome.parseAndroidSkinLayout(pixelLayout, skinDirectory: tempDir))
        #expect(pixelSkin.layoutSize == CGSize(width: 1466, height: 3101))
        #expect(pixelSkin.screenRect == CGRect(x: 60, y: 55, width: 1344, height: 2992))
        #expect(pixelSkin.screenCornerRadius == 108)
        #expect(pixelSkin.rotateImagesCCW == false)
        #expect(pixelSkin.maskImagePath != nil)

        let tabletLayout = """
            parts {
              device {
                display {
                  width 2560
                  height 1600
                  x 0
                  y 0
                }
              }
              portrait {
                background {
                  image back.webp
                }
                foreground {
                  mask mask.webp
                }
              }
            }
            layouts {
              landscape {
                width 2798
                height 1837
                event EV_SW:0:1
                part1 {
                  name portrait
                  x 0
                  y 0
                }
                part2 {
                  name device
                  x 119
                  y 117
                }
              }
            }
            """
        let tabletSkin = try #require(SimulatorDeviceChrome.parseAndroidSkinLayout(tabletLayout, skinDirectory: tempDir))
        #expect(tabletSkin.layoutSize == CGSize(width: 1837, height: 2798))
        #expect(tabletSkin.screenRect == CGRect(x: 117, y: 119, width: 1600, height: 2560))
        #expect(tabletSkin.rotateImagesCCW == true)
    }

    @Test("AndroidConsoleClient parses emulator serial ports and formats mouse events")
    func consoleClientHelpers() {
        #expect(AndroidConsoleClient.port(fromSerial: "emulator-5554") == 5554)
        #expect(AndroidConsoleClient.port(fromSerial: "emulator-5556") == 5556)
        #expect(AndroidConsoleClient.port(fromSerial: "R5CX123") == nil)
        #expect(AndroidConsoleClient.port(fromSerial: "emulator-0") == nil)
        #expect(AndroidConsoleClient.formatMouseEvent(x: 540, y: 1200, pressed: true) == "event mouse 540 1200 0 1")
        #expect(AndroidConsoleClient.formatMouseEvent(x: 540, y: 1200, pressed: false) == "event mouse 540 1200 0 0")
    }

    @Test("AnnexBNALParser.flushTrailing emits a final frame without waiting for a sentinel")
    func flushesTrailingNAL() {
        var parser = AnnexBNALParser()
        let singleFrame = Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x10])
        #expect(parser.append(singleFrame).isEmpty)
        #expect(parser.hasBufferedData)
        #expect(parser.flushTrailing() == Data([0x65, 0x88, 0x84, 0x10]))
        #expect(!parser.hasBufferedData)
        #expect(parser.flushTrailing() == nil)
    }
}
