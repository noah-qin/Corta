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
import SwiftUI
import Testing
@testable import Corta

struct AndroidSkinTests {
    private let size = CGSize(width: 32, height: 64)
    private let panel = CGSize(width: 1344, height: 2992)
    private let spec = "m 719,99.5 a 47,47 0 0 0 -94,0 47,47 0 0 0 94,0 z @left"

    // Synthetic lossless WebP fixtures: a two-pixel rim and a single opaque
    // pixel on a transparent panel. No SDK installation or artwork required.
    private let rim = "UklGRjQAAABXRUJQVlA4TCcAAAAvI8AQEA8wGqMxGvMf8FDTSBLy0JJ/tfck4MuI/gcA5FEistcBQB4A"
    private let mask = "UklGRigAAABXRUJQVlA4TBsAAAAvH8APEA8wGqMxGvMf8BASEPwfLqoR/U9CfgEA"

    private func metadata(_ root: URL, name: String = "example") -> AndroidAVDMetadata {
        AndroidAVDMetadata(avdName: "test", displayName: "Test", apiLevel: "37", avdDirectoryURL: root,
                           iniURL: root.appendingPathComponent("test.ini"), lcdWidth: 32, lcdHeight: 64,
                           lcdDensity: 420, skinName: name)
    }

    private func fixture(_ root: URL, name: String = "example") throws -> URL {
        let dir = root.appendingPathComponent("skins/\(name)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = """
        parts {
          device { display { width 32 height 64 corner_radius 4 } }
          portrait { background { image back.webp } foreground { mask mask.webp cutout hole } }
        }
        layouts { portrait { part2 { name device x 2 y 2 } } }
        """
        try text.write(to: dir.appendingPathComponent("layout"), atomically: true, encoding: .utf8)
        try #require(Data(base64Encoded: rim)).write(to: dir.appendingPathComponent("back.webp"))
        try #require(Data(base64Encoded: mask)).write(to: dir.appendingPathComponent("mask.webp"))
        return dir
    }

    @Test("Named SDK skins resolve with the correct offset, foreground and native size")
    func installedSkin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try fixture(root)
        var meta = metadata(root)
        let skin = try #require(AndroidDeviceSkin.resolve(metadata: meta, panel: size, sdk: root))
        #expect(skin.asset.screen == CGRect(x: 2, y: 2, width: 32, height: 64))
        #expect(skin.corners == .uniform(4))
        #expect(skin.mask?.width == 32)
        meta.skinPath = directory.path
        #expect(AndroidDeviceSkin.resolve(metadata: meta, panel: size, sdk: root)?.asset == skin.asset)
        #expect(AndroidDeviceSkin.resolve(metadata: meta, panel: panel, sdk: root) == nil)
        #expect(AndroidDeviceSkin.resolve(metadata: meta, panel: size, sdk: nil) == nil)
        #expect(AndroidDeviceSkin.resolve(metadata: metadata(root, name: "../example"), panel: size, sdk: root) == nil)
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_PIXEL_SOURCE"] == "1"))
    func pixelSourceAndSeams() async throws {
        let id = AndroidEmulatorManager.makeUDID(avdName: "Corta_Test_Pixel_10")
        let devices = await AndroidEmulatorManager.listDevices()
        let device = try #require(devices.first { $0.udid == id && $0.state == "Booted" })
        let serial = try #require(await AndroidEmulatorManager.resolvedSerial(for: id))
        let controller = SimulatorLiveDisplayController()
        let renderer = controller.renderer
        let stream = AndroidScreenStream(
            udid: id, serial: serial, displaySize: panel,
            onSurfaceUpdate: { renderer.update(surface: $0, lease: $1) },
            onFailure: { _ in Issue.record("Android stream stopped") })
        stream.setDisplayPixelSize(CGSize(width: 566, height: 1262))
        stream.start()
        defer { stream.stop() }
        try await Task.sleep(for: .seconds(2))
        let initial = stream.metrics
        for _ in 0..<40 {
            // Repeated SwiftUI layout while a 60 Hz guest is active.
            stream.setDisplayPixelSize(CGSize(width: 566, height: 1262))
            try await Task.sleep(for: .milliseconds(100))
        }
        let final = stream.metrics
        let image = try #require(renderer.captureCurrentSnapshotImage(maxLongEdge: panel.height))
        print("Corta Pixel source", image.size, final.received - initial.received,
              "gaps", final.skipped - initial.skipped)
        #expect(image.size == panel)
        let model = SimulatorSidebarModel()
        defer { model.device = nil }
        model.device = device
        model.chromeProfile = SimulatorDeviceChrome.resolve(udid: id, deviceTypeIdentifier: nil)
        model.chromeProfile.androidCornerRadiiPixels = .uniform(153)
        try #require(model.chromeProfile.androidSkin?.mask != nil)
        // With a black guest, any green inside the rim is the canvas
        // leaking through the joint between the live view and the skin.
        for landscape in [false, true] {
            let size = landscape ? CGSize(width: panel.height, height: panel.width) : panel
            model.orientation = landscape ? .landscapeRight : .portrait
            model.previewImage = NSImage(size: size, flipped: false) { rect in
                NSColor.black.setFill()
                rect.fill()
                return true
            }
            try checkSeams(model: model, controller: controller, landscape: landscape)
        }
    }

    @MainActor private func checkSeams(
        model: SimulatorSidebarModel, controller: SimulatorLiveDisplayController, landscape: Bool
    ) throws {
        let size = landscape ? CGSize(width: 690, height: 662) : CGSize(width: 662, height: 690)
        let stage = SimulatorDeviceStage(model: model, liveDisplayController: controller)
            .frame(width: size.width, height: size.height)
            .background(Color.green)
            .environment(\.displayScale, 2)
        let renderer = ImageRenderer(content: stage)
        renderer.scale = 2
        let result = try #require(renderer.cgImage)
        let width = result.width, height = result.height
        let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.draw(result, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try #require(bitmap.data?.assumingMemoryBound(to: UInt8.self))
        var leaks = 0
        var rows = 0
        // Search each row between the black inner rails. Skip the silver
        // exterior and start/end outside the screen on the round corners.
        for row in 0..<height {
            let base = row * width * 4
            let black = { (x: Int) in bytes[base + x * 4 + 1] < 20 }
            guard let left = (0..<width).first(where: black), let right = (0..<width).last(where: black),
                  right - left > width / 5 else { continue }
            rows += 1
            for column in left...right {
                let offset = base + column * 4
                if Int(bytes[offset + 1]) > max(Int(bytes[offset]), Int(bytes[offset + 2])) + 30 { leaks += 1 }
            }
        }
        print("Corta Pixel seams", landscape, rows, "rows,", leaks, "leaking pixels")
        #expect(rows > height / 3)
        #expect(leaks == 0)
    }

    @Test("Missing, malformed, linked or mismatched masks invalidate even a previously cached skin")
    func incompleteSkin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let meta = metadata(root)
        func resolve() -> AndroidDeviceSkin? {
            AndroidDeviceSkin.resolve(metadata: meta, panel: size, sdk: root)
        }
        #expect(resolve() == nil)
        let dir = try fixture(root)
        #expect(resolve() != nil)
        let file = dir.appendingPathComponent("mask.webp")
        try FileManager.default.removeItem(at: file)
        #expect(resolve() == nil)
        try Data([0, 1]).write(to: file)
        #expect(resolve() == nil)
        try #require(Data(base64Encoded: rim)).write(to: file)
        #expect(resolve() == nil)
        let target = root.appendingPathComponent("other.webp")
        try #require(Data(base64Encoded: mask)).write(to: target)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(resolve() == nil)
    }

    @Test("Foldables select the layout matching their current panel", arguments: ["default", "closed"])
    func foldable(path: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = try fixture(root, name: "example/\(path)")
        let skin = try #require(AndroidDeviceSkin.resolve(metadata: metadata(root), panel: size, sdk: root))
        #expect(skin.asset.url.deletingLastPathComponent().path == dir.path)
    }

    private func display(_ path: String) -> String {
        """
        DisplayDeviceInfo{"Built-in Screen": uniqueId="local:42", 1344 x 2992, cutout DisplayCutout{insets=Rect(0, 159 - 0, 0) \
        boundingRect={Bounds=[Rect(615, 0 - 730, 159)]} cutoutPathParserInfo={CutoutPathParserInfo{displayWidth=1344 displayHeight=2992 \
        physicalDisplayWidth=1344 physicalDisplayHeight=2992 density={3.0} cutoutSpec={\(path)} rotation={0} scale={1.0} physicalPixelDisplaySizeRatio={1.0}}}}}
        """
    }

    @Test("A folded display selects only the committed, powered panel and its own camera")
    func activeDisplay() throws {
        let outer = display(spec).replacingOccurrences(of: "cutout DisplayCutout",
                                                      with: "state ON, committedState ON, cutout DisplayCutout")
        let inner = outer.replacingOccurrences(of: "local:42", with: "local:9")
        let inactive = inner.replacingOccurrences(of: "state ON, committedState ON",
                                                 with: "state OFF, committedState OFF")
        let geometry = try #require(AndroidDisplayGeometry.parse(inactive + "\n" + outer, panel: size))
        #expect(geometry.displayID == 42)
        #expect(geometry.activePanel == panel)
        #expect(geometry.camera?.width == 94)
        #expect(AndroidDisplayGeometry.parse(outer + "\n" + inner, panel: panel) == nil)
        #expect(AndroidDisplayGeometry.parse(inactive + "\n" + inactive, panel: panel) == nil)
    }

    @Test("Camera geometry uses the two arcs, including the left offset, never the padded inset")
    func cameras() {
        let centered = AndroidDisplayGeometry.parse(display(spec), panel: panel)
        #expect(centered?.camera == CGRect(x: 625, y: 52.5, width: 94, height: 94))
        let left = spec.replacingOccurrences(of: "719", with: "150")
        #expect(AndroidDisplayGeometry.parse(display(left), panel: panel)?.camera?.midX == 103)
        #expect(AndroidDisplayGeometry.parse(display(spec), panel: size)?.camera == nil)
        for unknown in ["", "M 0 0 H 400 V 20 Z", spec + " @dp", spec.replacingOccurrences(of: "719", with: "1")] {
            #expect(AndroidDisplayGeometry.parse(display(unknown), panel: panel)?.camera == nil)
        }
    }
}

extension AndroidSkinTests {
    @MainActor
    @Test("A rotated tablet snapshot and live stream use the same natural panel")
    func rotatedTablet() throws {
        let model = SimulatorSidebarModel()
        model.device = CortaIPCDevice(udid: "android:tablet", name: "Tablet", runtime: "37",
                                      state: "Booted", platform: "android")
        model.orientation = .landscapeLeft
        let natural = CGSize(width: 2560, height: 1600)
        model.chromeProfile = .defaultTablet
        model.chromeProfile.androidPanelSize = natural
        model.chromeProfile.androidCamera = CGRect(x: 1260, y: 20, width: 40, height: 40)
        func layout(for surface: CGSize) -> SimulatorDeviceStageLayout {
            SimulatorDeviceStageLayout(
                panelAspectSize: surface, availableSize: CGSize(width: 360, height: 720),
                isTurned: false, isAndroid: true, isTablet: true,
                display: model.chromeProfile.display(matching: surface), style: .device)
        }
        let snapshot = try #require(AndroidStageFrame(
            model: model, layout: layout(for: CGSize(width: 1600, height: 2560))))
        #expect(snapshot.tablet && snapshot.degrees == -90)
        let camera = try #require(snapshot.camera)
        #expect(abs(camera.midX - snapshot.screen.width / 2) < 0.0001)
        model.hasLiveStream = true
        // ImageFormat.rotation is already applied to both live and still pixels.
        model.androidDisplay = .init(rotation: 1)
        let rotated = CGSize(width: natural.height, height: natural.width)
        let live = try #require(AndroidStageFrame(model: model, layout: layout(for: rotated)))
        #expect(live.degrees == -90 && live.screen == snapshot.screen)
        #expect(live.camera == snapshot.camera)
        let other = layout(for: CGSize(width: 2160, height: 2160))
        #expect(AndroidStageFrame(model: model, layout: other)?.camera == nil)
    }

    @MainActor
    @Test("Android defaults to device mode, keeps the manual style and never doubles a cutout")
    func modeSelection() throws {
        let model = SimulatorSidebarModel()
        #expect(model.frameStyle == .compact)
        model.device = CortaIPCDevice(udid: "android:test", name: "Test", runtime: "37",
                                      state: "Booted", platform: "android")
        #expect(model.frameStyle == .device)
        model.chromeProfile.androidPanelSize = size
        let layout = SimulatorDeviceStageLayout(
            panelAspectSize: size, availableSize: CGSize(width: 320, height: 720),
            isTurned: false, isAndroid: true, isTablet: false,
            display: model.chromeProfile.display(matching: size), style: .device)
        let plain = try #require(AndroidStageFrame(model: model, layout: layout))
        #expect(plain.skin == nil && plain.camera == nil)
        model.chromeProfile.androidCamera = CGRect(x: 15, y: 2, width: 2, height: 2)
        #expect(AndroidStageFrame(model: model, layout: layout)?.camera?.midX == layout.screenSize.width / 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try fixture(root)
        model.chromeProfile.androidSkin = AndroidDeviceSkin.resolve(metadata: metadata(root), panel: size, sdk: root)
        let official = try #require(AndroidStageFrame(model: model, layout: layout))
        #expect(official.skin != nil && official.camera == nil)
        #expect(plain.screenClipRadii == layout.screenCornerRadii)
        #expect(official.screenClipRadii == .uniform(official.screen.width * 4 / size.width))
        model.frameStyle = .screen
        #expect(AndroidStageFrame(model: model, layout: layout) == nil)
        model.androidDisplay = .init(rotation: 3, folded: CGRect(x: 0, y: 0, width: 12, height: 24))
        model.androidTurnDegrees = 90
        model.device = CortaIPCDevice(udid: "android:other", name: "Other", runtime: "37",
                                      state: "Booted", platform: "android")
        #expect(model.chromeProfile.androidSkin == nil && model.chromeProfile.androidCamera == nil)
        #expect(model.androidDisplay == AndroidEmulatorMessages.Display())
        #expect(model.androidTurnDegrees == 0)
        #expect(model.frameStyle == .screen)
        model.device = nil
        #expect(model.frameStyle == .screen)
    }
}
