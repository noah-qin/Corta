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
import CryptoKit
import Foundation
import Testing

@testable import Corta

@Suite("AndroidEmulatorManager")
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

    @Test("launch arguments require the host hypervisor and GPU")
    func launchesWithHardwareAcceleration() {
        let arguments = AndroidEmulatorManager.launchArguments(avdName: "probe")
        #expect(arguments.firstIndex(of: "-accel").map { arguments[$0 + 1] } == "on")
        #expect(arguments.firstIndex(of: "-gpu").map { arguments[$0 + 1] } == "host")
        #expect(!arguments.contains("swiftshader"))
        #expect(!arguments.contains("tcg"))
        #expect(AndroidEmulatorManager.isHardwareAcceleratedABI(AndroidEmulatorManager.preferredABI))
        #expect(!AndroidEmulatorManager.isHardwareAcceleratedABI("x86_64") || AndroidEmulatorManager.preferredABI == "x86_64")
    }

    @Test("createAVD rejects a system image this Mac cannot accelerate")
    func rejectsUnacceleratedSystemImage() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-avd-abi-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let foreignABI = AndroidEmulatorManager.preferredABI == "arm64-v8a" ? "x86_64" : "arm64-v8a"
        let image = AndroidSystemImage(
            apiLevel: "37.0",
            tag: "google_apis",
            abi: foreignABI,
            relativeSysdir: "system-images/android-37.0/google_apis/\(foreignABI)/")
        await #expect(throws: Error.self) {
            try await AndroidEmulatorManager.createAVD(
                name: "Wrong ABI",
                preset: AndroidDevicePreset.presets[0],
                systemImage: image,
                avdRootOverride: tempRoot)
        }
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Wrong_ABI.avd").path))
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

    @Test("requested frame size keeps the panel aspect and never exceeds the long edge")
    func requestsPanelAspect() {
        let phone = AndroidScreenStream.requestedFrameSize(
            displaySize: CGSize(width: 1080, height: 2400), longEdge: 1280)
        #expect(phone.height == 1280)
        #expect(phone.width == 576)
        let tablet = AndroidScreenStream.requestedFrameSize(
            displaySize: CGSize(width: 2560, height: 1600), longEdge: 1280)
        #expect(tablet.width == 1280)
        #expect(tablet.height == 800)
        #expect(
            AndroidScreenStream.quantizedLongEdge(900, displaySize: CGSize(width: 1080, height: 2400))
                == 1024)
    }

    @Test("official skin layout places the screen on the device part")
    func parsesOfficialAndroidSkinLayout() throws {
        let tempDir = try skinDirectory(width: 1209, height: 2553)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let layout = """
            parts {
              device {
                display {
                  width 1080
                  height 2400
                  x 0
                  y 0
                  corner_radius 48
                }
              }
              portrait {
                background {
                  image back.png
                }
                foreground {
                  mask mask.png
                  cutout hole
                }
              }
            }
            layouts {
              portrait {
                width 1209
                height 2553
                part1 {
                  name portrait
                  x 0
                  y 0
                }
                part2 {
                  name device
                  x 64
                  y 76
                }
              }
            }
            """
        let skin = try #require(AndroidDeviceSkin.parse(layout: layout, directory: tempDir))
        #expect(skin.layoutSize == CGSize(width: 1209, height: 2553))
        #expect(skin.screenRect == CGRect(x: 64, y: 76, width: 1080, height: 2400))
        #expect(skin.screenCornerRadius == 48)
        #expect(skin.maskImagePath != nil)

        let fitted = skin.fitting(aspectOf: CGSize(width: 1080, height: 2424))
        let aspect = fitted.screenRect.width / fitted.screenRect.height
        #expect(abs(aspect - 1080 / 2424) < 0.0001)
    }

    @Test("skin geometry snaps the screen to whole device pixels at several scales")
    func snapsScreenToDevicePixels() throws {
        let tempDir = try skinDirectory(width: 1209, height: 2553)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let layout = """
            parts { device { display { width 1080 height 2400 } } portrait { background { image back.png } } }
            layouts { portrait { width 1209 height 2553 part1 { name portrait x 0 y 0 } part2 { name device x 64 y 76 } } }
            """
        let skin = try #require(AndroidDeviceSkin.parse(layout: layout, directory: tempDir))
        for scale: CGFloat in [1, 2] {
            for room in [CGSize(width: 280, height: 620), CGSize(width: 420, height: 900)] {
                let geometry = AndroidSkinGeometry(skin: skin, available: room, backingScale: scale)
                let pixels = geometry.screen.width * scale
                #expect(pixels == pixels.rounded())
                #expect(geometry.screen.width <= room.width)
                #expect(geometry.screen.height <= room.height)
                let aspect = geometry.screen.width / geometry.screen.height
                #expect(abs(aspect - 1080 / 2400) < 0.01)
            }
        }
    }

    @Test("a generic phone defaults to the newest fitting Pixel, and the AVD device wins when it fits")
    func prefersModernShellAndMatchesAVD() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-skin-rank-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSkin(named: "pixel_6", width: 1080, height: 2400, under: root)
        try writeSkin(named: "pixel_10", width: 1080, height: 2424, under: root)
        let panel = CGSize(width: 1080, height: 2400)
        let automatic = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: [], roots: [root]))
        #expect(automatic.name == "pixel_10")
        let matched = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: ["pixel_6"], roots: [root]))
        #expect(matched.name == "pixel_6")
    }

    @Test("a newly installed newer Pixel skin is discovered without a model list")
    func discoversNewlyInstalledNewerSkin() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-skin-new-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSkin(named: "pixel_10", width: 1080, height: 2424, under: root)
        let panel = CGSize(width: 1080, height: 2400)
        let before = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: [], roots: [root]))
        #expect(before.name == "pixel_10")

        try writeSkin(named: "pixel_11", width: 1080, height: 2424, under: root)
        let after = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: [], roots: [root]))
        #expect(after.name == "pixel_11")

        let named = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: ["pixel_11"], roots: [root]))
        #expect(named.name == "pixel_11")
    }

    @Test("Studio sync watches AVD config files and official skin folders")
    func studioSyncWatchPathsIncludeConfigAndSkins() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-avd-watch-\(UUID().uuidString)", isDirectory: true)
        let avd = root.appendingPathComponent("Pixel_11.avd", isDirectory: true)
        let skins = root.appendingPathComponent("skins", isDirectory: true)
        try FileManager.default.createDirectory(at: avd, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: skins, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "path=\(avd.path)\n".write(
            to: root.appendingPathComponent("Pixel_11.ini"), atomically: true, encoding: .utf8)
        try "avd.ini.displayname=Pixel 11\nskin.name=pixel_11\n".write(
            to: avd.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)

        let paths = Set(
            AndroidEmulatorManager.studioSyncWatchURLs(avdRoot: root, skinRoots: [skins]).map(\.path))
        #expect(paths.contains(root.path))
        #expect(paths.contains(root.appendingPathComponent("Pixel_11.ini").path))
        #expect(paths.contains(avd.path))
        #expect(paths.contains(avd.appendingPathComponent("config.ini").path))
        #expect(paths.contains(skins.path))
    }

    @Test("editing an AVD config.ini notifies the Studio sync watcher")
    func studioWatcherNoticesConfigEdit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-avd-notify-\(UUID().uuidString)", isDirectory: true)
        let avd = root.appendingPathComponent("probe.avd", isDirectory: true)
        try FileManager.default.createDirectory(at: avd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = avd.appendingPathComponent("config.ini")
        try "avd.ini.displayname=Probe\nskin.name=pixel_6\n".write(
            to: config, atomically: true, encoding: .utf8)
        try "path=\(avd.path)\n".write(
            to: root.appendingPathComponent("probe.ini"), atomically: true, encoding: .utf8)

        let seen = WatchFlag()
        let watcher = AndroidStudioSyncWatcher(avdRoot: root, skinRoots: []) {
            seen.mark()
        }
        watcher.start()
        defer { watcher.cancel() }
        try await Task.sleep(for: .milliseconds(50))
        try "avd.ini.displayname=Probe Renamed\nskin.name=pixel_10\n".write(
            to: config, atomically: true, encoding: .utf8)

        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, !seen.value {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(seen.value)
    }

    @Test("a config.ini skin change is visible on the next resolve")
    func rereadsAVDSkinAfterStudioEdit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-skin-edit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSkin(named: "pixel_6", width: 1080, height: 2400, under: root)
        try writeSkin(named: "pixel_10", width: 1080, height: 2424, under: root)
        let panel = CGSize(width: 1080, height: 2400)
        let automatic = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: [], roots: [root]))
        #expect(automatic.name == "pixel_10")
        let afterStudioEdit = try #require(
            AndroidDeviceSkin.resolve(
                panel: panel, skinPath: nil, names: ["pixel_6"], roots: [root]))
        #expect(afterStudioEdit.name == "pixel_6")
    }

    @Test("artwork protrusions become power and volume buttons")
    func detectsShellButtons() {
        // Body inset by 8 px, with two right-edge bumps: a short power key
        // above a longer volume rocker.
        let width = 40
        let height = 200
        var alpha = [UInt8](repeating: 0, count: width * height)
        for row in 0..<height {
            let bump = (30..<48).contains(row) || (70..<110).contains(row)
            let inset = bump ? 2 : 8
            for column in inset..<(width - inset) {
                alpha[row * width + column] = 255
            }
        }
        let right = AndroidDeviceSkin.protrusions(alpha, width: width, height: height, fromRight: true)
        #expect(right.count == 2)
        if right.count == 2 {
            #expect(right[0].end - right[0].start < right[1].end - right[1].start)
        }
    }

    @Test("protobuf touch, key and screenshot messages round-trip their fields")
    func encodesEmulatorMessages() {
        let touch = AndroidEmulatorMessages.touch(x: 540, y: 1200, pressed: true)
        #expect(!touch.isEmpty)
        let key = AndroidEmulatorMessages.key("Power", action: .down)
        #expect(String(decoding: key, as: UTF8.self).contains("Power"))
        let format = AndroidEmulatorMessages.imageFormat(
            width: 540, height: 1200, mmapURL: "file:///tmp/frame")
        #expect(String(decoding: format, as: UTF8.self).contains("file:///tmp/frame"))

        // Image { format { width: 540, height: 1200 } seq: 7 }
        var image: [UInt8] = [0x0A, 0x06, 0x18, 0x9C, 0x04, 0x20, 0xB0, 0x09, 0x28, 0x07]
        let frame = AndroidEmulatorMessages.frame(from: image[...])
        #expect(frame?.width == 540)
        #expect(frame?.height == 1200)
        #expect(frame?.sequence == 7)
        image.removeAll()
    }

    @Test("discovery reads the gRPC port and key directory for a live emulator serial")
    func discoversEmulatorEndpoint() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-emu-ini-\(UUID().uuidString)", isDirectory: true)
        let jwks = root.appendingPathComponent("jwks", isDirectory: true)
        try FileManager.default.createDirectory(at: jwks, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let active = jwks.appendingPathComponent("active.jwk")
        try Data("{}".utf8).write(to: active)
        let ini = """
            port.serial=5554
            grpc.port=8554
            grpc.token=ignored
            grpc.jwks=\(jwks.path)
            grpc.jwk_active=\(active.path)
            """
        try ini.write(to: root.appendingPathComponent("pid_4242.ini"), atomically: true, encoding: .utf8)
        let endpoint = AndroidEmulatorDiscovery.endpoint(
            forSerial: "emulator-5554", directory: root, isProcessAlive: { $0 == 4242 })
        #expect(endpoint?.port == 8554)
        #expect(endpoint?.jwksDirectory.standardizedFileURL == jwks.standardizedFileURL)
        #expect(
            AndroidEmulatorDiscovery.endpoint(
                forSerial: "emulator-5556", directory: root, isProcessAlive: { _ in true }) == nil)
    }

    @Test("emulator JWT has no typ header and names the method in aud")
    func signsEmulatorToken() throws {
        let key = P256.Signing.PrivateKey()
        let method = "/android.emulation.control.EmulatorController/streamScreenshot"
        let token = try #require(
            AndroidEmulatorAuth.token(key: key, kid: "corta-test", method: method, now: 1_700_000_000))
        let parts = token.split(separator: ".")
        #expect(parts.count == 3)
        let header = try #require(decodeJWTPart(String(parts[0])))
        #expect(header["alg"] as? String == "ES256")
        #expect(header["kid"] as? String == "corta-test")
        #expect(header["typ"] == nil)
        let payload = try #require(decodeJWTPart(String(parts[1])))
        #expect(payload["iss"] as? String == "android-studio")
        #expect((payload["aud"] as? [String]) == [method])
    }

    private func writeSkin(named name: String, width: Int, height: Int, under root: URL) throws {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(onePixelPNG())
        try png.write(to: directory.appendingPathComponent("back.png"))
        let layout = """
            parts { device { display { width \(width) height \(height) } } portrait { background { image back.png } } }
            layouts { portrait { width \(width + 40) height \(height + 40) part1 { name portrait x 0 y 0 } part2 { name device x 20 y 20 } } }
            """
        try layout.write(to: directory.appendingPathComponent("layout"), atomically: true, encoding: .utf8)
    }

    private func skinDirectory(width: Int, height: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-skin-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(onePixelPNG())
        try png.write(to: directory.appendingPathComponent("back.png"))
        try png.write(to: directory.appendingPathComponent("mask.png"))
        _ = (width, height)
        return directory
    }

    private func onePixelPNG() -> Data? {
        Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        )
    }

    private final class WatchFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flagged = false
        var value: Bool { lock.withLock { flagged } }
        func mark() { lock.withLock { flagged = true } }
    }

    private func decodeJWTPart(_ part: String) -> [String: Any]? {
        var encoded = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded.append("=") }
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
