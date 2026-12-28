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
    @MainActor
    @Test("AVD names remain distinct and an ambiguous target is never chosen")
    func explicitTarget() throws {
        let tracker = SimulatorLifecycleTracker()
        tracker.markBootedByCorta(udid: "android:Pixel_XL")
        #expect(!tracker.isOwnedByCorta(udid: "android:PIXEL_XL"))
        #expect(tracker.drainOwnedUDIDs() == ["android:Pixel_XL"])
        let list = ["Pixel_XL", "PIXEL_XL"].map {
            CortaIPCDevice(udid: "android:" + $0, name: $0, runtime: "37", state: "Booted", platform: "android")
        }
        #expect(throws: CortaIPCError.self) {
            try CortaIPCRouter.select(list, udid: nil, name: nil, boot: false)
        }
        let selected = try CortaIPCRouter.select(list, udid: "android:PIXEL_XL", name: nil, boot: true)
        #expect(selected.name == "PIXEL_XL")
        #expect(throws: CortaIPCError.self) {
            try CortaIPCRouter.select(list, udid: "android:pixel_xl", name: nil, boot: true)
        }
    }

    @MainActor
    @Test("Pixel units include 0 and 1, invalid dimensions and out-of-range positions fail closed")
    func explicitCoordinates() throws {
        let size = CGSize(width: 100, height: 200)
        let point = try CortaIPCRouter.point(1, 0, pixels: true, size: size)
        #expect(point == CGPoint(x: 0.01, y: 0))
        #expect(throws: CortaIPCError.self) { try CortaIPCRouter.point(100, 0, pixels: true, size: size) }
        #expect(throws: CortaIPCError.self) { try CortaIPCRouter.point(0, 0, pixels: true, size: nil) }
        #expect(throws: CortaIPCError.self) { try CortaIPCRouter.point(.infinity, 0, pixels: false, size: size) }
        #expect(throws: CortaIPCError.self) { try CortaIPCRouter.point(2, 0, pixels: false, size: nil) }
    }

    @Test("Exclusive publishing preserves a competing file and rejects invalid media")
    func publishWithoutOverwrite() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: base) }
        let url = try SimulatorTempStorage.validateOutputPath(base.appendingPathComponent("result.png").path)
        let original = Data("existing".utf8)
        try SimulatorTempStorage.publish(original, to: url)
        #expect(throws: CortaIPCError.self) { try SimulatorTempStorage.publish(Data(), to: url) }
        #expect(try Data(contentsOf: url) == original)
        #expect(throws: CortaIPCError.self) { try SimulatorTempStorage.validateOutputPath(url.path) }
        #expect(throws: CortaIPCError.self) { try SimulatorTempStorage.dimensions(original) }
        let video = base.appendingPathComponent("video.mp4")
        await #expect(throws: (any Error).self) { try await SimulatorRecordings.validateAndPublish(url, to: video) }
        #expect(!FileManager.default.fileExists(atPath: video.path))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Android frame slot stays busy while any renderer or GPU reader holds it")
    func frameLease() throws {
        let slot = AndroidFrameSlot()
        var gpu: AndroidFrameLease?
        do {
            let latest = try #require(slot.acquire())
            gpu = latest
            #expect(slot.acquire() == nil)
        }
        withExtendedLifetime(gpu) { #expect(slot.acquire() == nil) }
        gpu = nil
        #expect(slot.acquire() != nil)
    }

    @Test("Busy Android slots wake the latest producer even if release wins the race")
    func frameWakeup() throws {
        let slot = AndroidFrameSlot()
        let count = Mutex(0)
        var reader = slot.acquire()
        try #require(reader != nil)
        slot.whenAvailable { count.withLock { $0 += 100 } }
        slot.whenAvailable { count.withLock { $0 += 1 } }
        withExtendedLifetime(reader) { #expect(count.withLock { $0 } == 0) }
        reader = nil
        #expect(count.withLock { $0 } == 1)
        slot.whenAvailable { count.withLock { $0 += 1 } }
        #expect(count.withLock { $0 } == 2)
    }

    @Test("Guest keyboard fallback validates the whole string before sending keys")
    func keyboardFallback() throws {
        let keys = try SimulatorAutomation.keyboardStrokes("Az 1!")
        #expect(keys.map(\.0) == [4, 29, 44, 30, 30])
        #expect(keys.map(\.1) == [true, false, false, false, true])
        #expect(throws: CortaIPCError.self) { try SimulatorAutomation.keyboardStrokes("ab测试") }
        #expect(SimulatorAutomation.androidInputArgument("Corta A+1@dev.test") == "'Corta%sA+1@dev.test'")
        for value in ["", "a\nb", "ab测试", "'", "$", "%s", ";", "a\\b"] {
            #expect(SimulatorAutomation.androidInputArgument(value) == nil)
        }
    }

    @Test("Native iOS elements use display pixels and reject invalid bounds")
    func nativeIOSHierarchy() throws {
        let data = Data(
            #"[{"text":"你好","role":"AXTextField","identifier":"note","depth":1,"bounds":[0.05,0.1,0.95,0.4]}]"#.utf8)
        let size = CGSize(width: 1200, height: 2600)
        let item = try #require(SimulatorAutomation.nativeElements(data, size: size).first)
        #expect(item.identifier == "note")
        #expect(item.text == "你好")
        #expect(item.bounds == [60, 260, 1140, 1040])
        let invalid = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "0.95", with: "2").utf8)
        #expect(throws: CortaIPCError.self) { try SimulatorAutomation.nativeElements(invalid, size: size) }
        #expect(throws: CortaIPCError.self) { try SimulatorAutomation.nativeElements(data, size: .zero) }
    }

    @Test("Android hierarchy hides password fields and preserves element geometry")
    func hierarchy() throws {
        let xml = """
        <hierarchy><node text="Settings" resource-id="title" bounds="[1,2][3,4]">
        <node text="secret" password="true" bounds="[0,0][3,4]"/></node></hierarchy>UI hierarchy dumped
        """
        let nodes = try AndroidHierarchy.parse(Data(xml.utf8))
        #expect(nodes.count == 1)
        #expect(nodes.first?.identifier == "title")
        #expect(nodes.first?.bounds == [1, 2, 3, 4])
        #expect(throws: CortaIPCError.self) { try AndroidHierarchy.parse(Data("invalid".utf8)) }
        #expect(SimulatorAutomation.currentSize(" init=100x200 cur=200x100 ") == CGSize(width: 200, height: 100))
        let report = "topResumedActivity=ActivityRecord{a u0 com.android.settings/.Settings t5}"
        #expect(AndroidEmulatorManager.foregroundPackage(report) == "com.android.settings")
    }

    @MainActor
    @Test("DeviceKit segmented iPad frames have continuous edges at every display size",
          .enabled(if: FileManager.default.fileExists(
              atPath: "/Library/Developer/DeviceKit/Chrome/tablet5.devicechrome")))
    func tabletArtwork() throws {
        let bundle = URL(fileURLWithPath: "/Library/Developer/DeviceKit/Chrome/tablet5.devicechrome")
        for size in [CGSize(width: 834, height: 1210), CGSize(width: 820, height: 1180)] {
            let asset = try #require(SimulatorShellAsset.apple(bundle: bundle, logicalSize: size))
            let image = try #require(SimulatorShellImages.image(asset))
            #expect(image.size == asset.size)
            let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            let inset = Int(asset.screen.minX * CGFloat(cgImage.width) / asset.size.width / 2)
            for step in 1...3 {
                let x = cgImage.width * step / 4, y = cgImage.height * step / 4
                for (column, row) in [(x, inset), (x, cgImage.height - inset), (inset, y), (cgImage.width - inset, y)] {
                    let color = try #require(bitmap.colorAt(x: column, y: row))
                    #expect(color.alphaComponent > 0.95)
                }
            }
        }
    }

    @Test("Screen-only layout leaves the full display and touch geometry intact")
    func screenOnly() {
        let profile = SimulatorDeviceChromeProfile.defaultPhone
        let layout = SimulatorDeviceStageLayout(
            panelAspectSize: profile.logicalScreenSize, availableSize: CGSize(width: 340, height: 760),
            isTurned: false, isAndroid: false, isTablet: false,
            display: profile.display(matching: .zero), style: .screen)
        #expect(layout.screenSize == layout.outerSize)
        #expect(layout.screenCornerRadii.isZero)
        #expect(!layout.hasHardwareButtons)
    }

    @MainActor
    @Test("CLI permissions isolate input, installation, screen content and shutdown")
    func cliPermissions() {
        var config = Configuration()
        let install = CortaIPCParams(app: "/tmp/Test.app")
        let empty = CortaIPCParams()
        #expect(!CortaIPCRouter.allows(.simClose, CortaIPCParams(shutdown: true), configuration: config))
        config.simulatorCLIInstall = false
        #expect(!CortaIPCRouter.allows(.simRun, install, configuration: config))
        #expect(CortaIPCRouter.allows(.simRun, empty, configuration: config))
        config.simulatorCLIInput = false
        #expect(!CortaIPCRouter.allows(.simTap, empty, configuration: config))
        #expect(!CortaIPCRouter.allows(.simPinch, empty, configuration: config))
        #expect(!CortaIPCRouter.allows(.simFold, empty, configuration: config))
        #expect(!CortaIPCRouter.allows(.simUnfold, empty, configuration: config))
        config.simulatorCLICapture = false
        #expect(!CortaIPCRouter.allows(.simScreenshot, empty, configuration: config))
        #expect(!CortaIPCRouter.allows(.simInspect, empty, configuration: config))
        #expect(CortaIPCRouter.allows(.simList, empty, configuration: config))
    }
}
