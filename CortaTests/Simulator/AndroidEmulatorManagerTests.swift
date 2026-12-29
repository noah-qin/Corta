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
    @Test("Explicit launch accepts only an activity in the requested package")
    func launcherComponent() {
        let pkg = "dev.corta.lab"
        func parse(_ value: String) -> String? {
            AndroidEmulatorManager.launcherComponent(value, package: pkg)
        }
        #expect(parse("priority=0 match=0x1\r\ndev.corta.lab/.Lab\r\n") == "dev.corta.lab/.Lab")
        #expect(parse("dev.corta.lab/dev.app.Main$Alias") == "dev.corta.lab/dev.app.Main$Alias")
        for invalid in ["", "No activity found", "other.app/.Main", "dev.corta.lab/",
                        "dev.corta.lab//.Lab", "dev.corta.lab/.Lab -D", "dev.corta.lab/.Lab'"] {
            #expect(parse(invalid) == nil)
        }
    }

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
        #expect(!AndroidEmulatorManager.isHardwareAcceleratedABI("x86_64")
            || AndroidEmulatorManager.preferredABI == "x86_64")
    }

    @Test("Android resource profiles only change explicit launches")
    func performanceProfiles() {
        let original = AndroidEmulatorManager.launchArguments(avdName: "Pixel")
        #expect(!original.contains("-lowram"))
        #expect(!original.contains("-vsync-rate"))
        #expect(Configuration().androidPerformance == .compact)
        for profile in AndroidPerformance.allCases {
            let settings = Configuration.parse("android-performance = \(profile.rawValue)").configuration
            #expect(settings.androidPerformance == profile)
            let args = AndroidEmulatorManager.launchArguments(avdName: "Pixel", profile: profile)
            #expect(args.prefix(original.count).elementsEqual(original))
            if profile != .standard {
                #expect(args.contains("-lowram"))
                #expect(args.contains("-no-snapshot-load"))
                #expect(args.contains("2048"))
            }
            #expect(args.contains("-cores") == (profile == .powerSaver))
            #expect(args.contains("-vsync-rate") == (profile == .powerSaver))
        }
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

        let abi = AndroidEmulatorManager.preferredABI
        let image = AndroidSystemImage(
            apiLevel: "37.0",
            tag: "google_apis_playstore",
            abi: abi,
            relativeSysdir: "system-images/android-37.0/google_apis_playstore/\(abi)/")
        let udid = try await AndroidEmulatorManager.createAVD(
            name: "Test Phone",
            preset: AndroidDevicePreset.presets[0],
            systemImage: image,
            avdRootOverride: tempRoot)
        #expect(udid == "android:Test_Phone")
        #expect(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("Test_Phone.ini").path))
        #expect(FileManager.default.fileExists(atPath: tempRoot
            .appendingPathComponent("Test_Phone.avd/config.ini").path))

        let config = tempRoot.appendingPathComponent("Test_Phone.avd/config.ini")
        let original = try Data(contentsOf: config)
        let twin = try await AndroidEmulatorManager.createAVD(
            name: "Test Phone", preset: AndroidDevicePreset.presets[0],
            systemImage: image, avdRootOverride: tempRoot)
        #expect(twin == "android:Test_Phone_2")
        try await AndroidEmulatorManager.deleteAVD(udid: twin, avdRootOverride: tempRoot)
        #expect(try Data(contentsOf: config) == original)
        try await AndroidEmulatorManager.deleteAVD(udid: udid, avdRootOverride: tempRoot)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tempRoot.path).isEmpty)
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
}

extension AndroidEmulatorManagerTests {
    @Test("parseDisplayCornerRadii extracts Pixel RoundedCorners and returns nil for generic AVDs")
    func parsesDisplayCornerRadii() {
        let pixelDump = """
              DisplayDeviceInfo{"Built-in Screen": uniqueId="local:4619827259835644672", 1344 x 2992, roundedCorners RoundedCorners{[RoundedCorner{position=TopLeft, radius=153, center=Point(153, 153)}, RoundedCorner{position=TopRight, radius=153, center=Point(1191, 153)}, RoundedCorner{position=BottomRight, radius=153, center=Point(1191, 2839)}, RoundedCorner{position=BottomLeft, radius=153, center=Point(153, 2839)}]}, FLAG_TRUSTED}
            """
        #expect(AndroidEmulatorManager.parseDisplayCornerRadii(from: pixelDump) == .uniform(153))

        let genericDump = """
                mBaseDisplayInfo=DisplayInfo{"Built-in Screen", real 1344 x 2992, density 480}
            """
        #expect(AndroidEmulatorManager.parseDisplayCornerRadii(from: genericDump) == nil)
    }

    @Test("resolveAndroid prefers cached live display corner radii over skin hint")
    func resolveAndroidUsesCachedCornerRadii() {
        let udid = "android:cache-corner-test-\(UUID().uuidString)"
        defer { AndroidEmulatorManager.cacheGeometry(nil, for: udid) }
        AndroidEmulatorManager.cacheGeometry(AndroidDisplayGeometry(corners: .uniform(153)), for: udid)
        let profile = SimulatorDeviceChrome.resolveAndroid(udid: udid)
        #expect(profile.androidCornerRadiiPixels == .uniform(153))
    }

    @Test("resolveAndroid produces a clean bezel profile with no hardware buttons")
    func resolveAndroidHasNoHardwareButtons() {
        let profile = SimulatorDeviceChrome.resolveAndroid(udid: "android-nonexistent-test")
        #expect(profile.buttons.isEmpty)
        #expect(profile.androidPanelSize.width > 0)
        #expect(profile.androidPanelSize.height > 0)
        #expect(profile.screenCornerRadiusPoints == 0)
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
        let image: [UInt8] = [0x0A, 0x06, 0x18, 0x9C, 0x04, 0x20, 0xB0, 0x09, 0x28, 0x07]
        let frame = AndroidEmulatorMessages.frame(from: image[...])
        #expect(frame?.width == 540)
        #expect(frame?.height == 1200)
        #expect(frame?.sequence == 7)
    }

    @Test func rotatedFramePreservesTimingAndFoldGeometry() throws {
        // ImageFormat with a quarter turn, 540 x 1200 pixels and a folded region.
        let image: [UInt8] = [
            10, 20, 18, 2, 8, 3, 24, 156, 4, 32, 176, 9,
            58, 8, 8, 100, 16, 120, 24, 4, 32, 6, 40, 7, 48, 172, 2,
        ]
        let frame = try #require(AndroidEmulatorMessages.frame(from: image[...]))
        #expect(frame.width == 540 && frame.height == 1200)
        #expect(frame.display.orientation == .landscapeRight)
        #expect(frame.display.folded == CGRect(x: 4, y: 6, width: 100, height: 120))
        #expect(frame.sequence == 7 && frame.timestampUs == 300)
    }

    @Test func malformedFrameMetadataIsRejected() {
        let samples: [[UInt8]] = [
            [10, 3, 24, 1], // Truncated format.
            [10, 2, 24, 128], // Unterminated width.
            [10, 4, 18, 2, 8, 4], // Unknown rotation.
            [10, 6, 58, 4, 8, 129, 128, 1], // Fold width exceeds 16384.
            [10, 2, 24, 1, 48, 128], // Truncated timestamp after a valid format.
        ]
        for sample in samples {
            #expect(AndroidEmulatorMessages.frame(from: sample[...]) == nil, "Invalid frame \(sample)")
        }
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
