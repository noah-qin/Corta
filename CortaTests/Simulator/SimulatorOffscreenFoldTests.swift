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
import Darwin
import Metal
import QuartzCore
import Testing

@testable import Corta

/// Only this test view tree is visible to the preview. The panel is
/// never ordered onto the desktop, and no screen capture is requested.
private final class FoldPanel: NSPanel {
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override var isVisible: Bool { true }
}

extension SimulatorMotionTests {
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_OFFSCREEN_FOLD"] != nil))
    func offscreenFold() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_OFFSCREEN_FOLD"])
        let device = try await unfoldedFixture(id)
        let sidebar = SimulatorSidebarViewController()
        let rect = NSRect(x: 0, y: 0, width: 670, height: 820)
        let panel = FoldPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                              backing: .buffered, defer: false)
        defer { sidebar.stop(); panel.contentViewController = nil }
        panel.contentViewController = sidebar
        panel.setContentSize(rect.size)
        sidebar.model.canvasColor = .white
        sidebar.view.wantsLayer = true
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try await waitForCanvas(sidebar, window: panel, id: id)
        let stage = try FoldStage(view: sidebar.view)
        defer { stage.renderer.layer = nil }
        var initial = 0
        for _ in 0..<20 {
            initial = try stage.width()
            if initial > 220 { break }
            try await Task.sleep(for: .milliseconds(60))
        }
        print("Corta offscreen initial", initial, rect.size)
        try #require(initial > 220)
        try stage.save("start")
        let markers = ProcessInfo.processInfo.environment["CORTA_FOLD_MARKERS"] == "1"
        if markers { try #require(stage.markerPose() == .upright) }
        if ProcessInfo.processInfo.environment["CORTA_TEST_XCUI_MATRIX"] == "1" {
            try await verifyMatrix(device, sidebar: sidebar)
        } else if let input = ProcessInfo.processInfo.environment["CORTA_NATIVE_SOAK_SECONDS"] {
            let duration = try #require(Int(input))
            try #require((10...1800).contains(duration))
            try await stage.sampleResources(seconds: duration, sidebar: sidebar, id: id)
        } else {
            try await verifyTransitions(id: id, panel: panel, stage: stage, sidebar: sidebar, markers: markers)
        }
    }

    @MainActor private func verifyMatrix(
        _ device: CortaIPCDevice, sidebar: SimulatorSidebarViewController
    ) async throws {
        let id = device.udid
        try #require(SimulatorTestRunner.enabled(id))
        try #require(await SimulatorTestRunner.shared.isReady(udid: id))
        try #require(DiagnosticsEnvironment.xcuiBundle() == "dev.noahqin.corta.tests.CortaProbe")
        try #require(ProcessInfo.processInfo.environment["CORTA_TEST_FIXTURE"] == "1")
        try #require(ProcessInfo.processInfo.environment["CORTA_TEST_CAPTURE"] != "1")
        let session = SimulatorSessionTests()
        for turn in 0..<4 {
            for angle in [90, 130, 0, 180] {
                let start = CACurrentMediaTime()
                try await CortaIPCRouter.switchPanel(device, opening: angle > 0, sidebar: sidebar, angle: angle)
                print("Corta hinge ms", angle, (CACurrentMediaTime() - start) * 1_000)
                try await Task.sleep(for: .milliseconds(800))
                let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
                try #require((panel.id == panel.primaryID) == (angle == 0))
                try #require(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
                for zoom: CGFloat in [1, 2] {
                    sidebar.model.zoom = zoom
                    try await Task.sleep(for: .milliseconds(180))
                    try await session.verifyFixture(device: device, sidebar: sidebar, panel: panel,
                                                     name: "\(turn)-\(angle)-\(zoom)")
                }
                sidebar.model.zoom = 1
            }
            let previous = try await SimulatorIntegratedPanel.confirmed(udid: id)
            let expected = try #require(previous.chassisOrientation?.rotated(.right))
            let actual = try await SimctlManager.rotate(udid: id, direction: .right)
            try #require(actual == expected)
        }
    }

    @MainActor private func checkSamples(
        _ index: Int, panel: NSPanel, widths: [Int], markers: [FoldMarkerDetector.Marker: Int]?
    ) throws {
        if let markers {
            print("Corta offscreen markers", index, markers)
            #expect(markers.count == 1 && markers[.upright, default: 0] > 0)
        }
        let minimum = try #require(widths.min())
        #expect(minimum > Int(panel.frame.width * 0.2))
        #expect(widths.count > 2)
    }

    @MainActor private func verifyTransitions(
        id: String, panel: NSPanel, stage: FoldStage, sidebar: SimulatorSidebarViewController, markers: Bool
    ) async throws {
        var before = try await SimulatorIntegratedPanel.confirmed(udid: id)
        for index in 0..<4 {
            let close = index.isMultiple(of: 2)
            let start = CACurrentMediaTime()
            let origin = before
            async let change = SimulatorHIDBridge.shared.switchDisplay(
                close ? .fold : .unfold, udid: id, from: origin)
            var widths = [Int]()
            var interrupted: CFTimeInterval?
            var samples = [FoldMarkerDetector.Marker: Int]()
            while CACurrentMediaTime() - start < 2.4 {
                try await Task.sleep(for: .milliseconds(25))
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                let width = try stage.width()
                if widths.last != width { widths.append(width) }
                if markers {
                    let pose = stage.markerPose()
                    if pose != .upright, samples[pose] == nil {
                        print("Corta marker interruption", index, pose, width, CACurrentMediaTime() - start)
                        try stage.save("\(pose.rawValue)-\(index)")
                    }
                    let time = CACurrentMediaTime()
                    if pose == .upright, let previous = interrupted {
                        print("Corta marker recovery ms", index, (time - previous) * 1_000)
                        interrupted = nil
                    } else if pose != .upright, interrupted == nil {
                        interrupted = time
                    }
                    samples[pose, default: 0] += 1
                }
            }
            print("Corta offscreen widths", index, widths, sidebar.model.nativePose as Any)
            try checkSamples(index, panel: panel, widths: widths, markers: markers ? samples : nil)
            before = try await change
            try stage.save("step-\(index)")
            try #require((before.id == before.primaryID) == close)
            #expect(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
        }
    }
}

@MainActor private struct FoldStage {
    let texture: any MTLTexture
    let queue: any MTLCommandQueue
    let renderer: CARenderer

    init(view: NSView) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(view.bounds.width), height: Int(view.bounds.height),
            mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        texture = try #require(device.makeTexture(descriptor: descriptor))
        queue = try #require(device.makeCommandQueue())
        renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        renderer.bounds = view.bounds
        var root = try #require(view.layer)
        while let parent = root.superlayer { root = parent }
        renderer.layer = root
    }

    func markerPose() -> FoldMarkerDetector.Marker {
        var row = [UInt32](repeating: 0, count: texture.width)
        var detector = FoldMarkerDetector()
        for y in stride(from: texture.height / 5, to: texture.height * 4 / 5, by: 12) {
            let region = MTLRegionMake2D(0, y, texture.width, 1)
            texture.getBytes(&row, bytesPerRow: texture.width * 4, from: region, mipmapLevel: 0)
            for x in stride(from: texture.width / 5, to: texture.width * 4 / 5, by: 12) {
                detector.sample(row[x], x: x - texture.width / 2, y: texture.height / 2 - y)
            }
        }
        return detector.pose
    }

    /// This measures the app process and offscreen layer tree, not scanout.
    func sampleResources(seconds: Int, sidebar: SimulatorSidebarViewController, id: String) async throws {
        let start = ContinuousClock.now
        var cpu = SimulatorProbeTests.cpuSeconds()
        let clock = CACurrentMediaTime()
        var previous = clock
        for step in stride(from: 0, through: seconds, by: 10) {
            try await Task.sleep(until: start + .seconds(step))
            try #require(sidebar.model.nativeDisplayID == id && sidebar.screenStream == nil)
            let span = try width()
            try #require(span > 130)
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            try #require(status == KERN_SUCCESS)
            let now = CACurrentMediaTime()
            let total = SimulatorProbeTests.cpuSeconds()
            let percent = step == 0 ? 0 : 100 * (total - cpu) / max(0.001, now - previous)
            print("Corta resources", now - clock, info.resident_size, info.phys_footprint,
                  texture.device.currentAllocatedSize, percent, span)
            cpu = total
            previous = now
        }
    }

    func save(_ name: String) throws {
        guard ProcessInfo.processInfo.environment["CORTA_TEST_CAPTURE"] == "1" else { return }
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: texture.width, pixelsHigh: texture.height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bitmapFormat: [],
            bytesPerRow: texture.width * 4, bitsPerPixel: 32))
        let bytes = try #require(image.bitmapData)
        // CARenderer emits bottom-up BGRA. AppKit's bitmap is top-down RGBA.
        var row = [UInt32](repeating: 0, count: texture.width)
        for y in 0..<texture.height {
            let region = MTLRegionMake2D(0, texture.height - y - 1, texture.width, 1)
            texture.getBytes(&row, bytesPerRow: texture.width * 4, from: region, mipmapLevel: 0)
            for (x, pixel) in row.enumerated() {
                let destination = bytes.advanced(by: y * image.bytesPerRow + x * 4)
                destination[0] = UInt8(truncatingIfNeeded: pixel >> 16)
                destination[1] = UInt8(truncatingIfNeeded: pixel >> 8)
                destination[2] = UInt8(truncatingIfNeeded: pixel)
                destination[3] = UInt8(truncatingIfNeeded: pixel >> 24)
            }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Corta-layer-\(name)-\(UUID().uuidString).png")
        let data = try #require(image.representation(using: .png, properties: [:]))
        try data.write(to: url)
        print("Corta layer", url.path)
    }

    func width() throws -> Int {
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let fence = try #require(queue.makeCommandBuffer())
        fence.commit()
        fence.waitUntilCompleted()
        var row = [UInt32](repeating: 0, count: texture.width)
        let region = MTLRegionMake2D(0, texture.height / 2, texture.width, 1)
        texture.getBytes(&row, bytesPerRow: texture.width * 4, from: region, mipmapLevel: 0)
        let dark = { (value: UInt32) in value >> 24 > 128 && (value >> 16) & 255 < 210 }
        return (row.lastIndex(where: dark) ?? 0) - (row.firstIndex(where: dark) ?? 0)
    }
}
