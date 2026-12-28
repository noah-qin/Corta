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
        var before = try await SimulatorIntegratedPanel.confirmed(udid: id)
        for index in 0..<4 {
            let close = index.isMultiple(of: 2)
            let start = CACurrentMediaTime()
            let origin = before
            async let change = SimulatorHIDBridge.shared.switchDisplay(
                close ? .fold : .unfold, udid: id, from: origin)
            var widths = [Int]()
            while CACurrentMediaTime() - start < 2.4 {
                try await Task.sleep(for: .milliseconds(25))
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                let width = try stage.width()
                if widths.last != width { widths.append(width) }
            }
            print("Corta offscreen widths", index, widths, sidebar.model.nativePose as Any)
            let minimum = try #require(widths.min())
            #expect(minimum > Int(rect.width * 0.2))
            #expect(widths.count > 2)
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

    func save(_ name: String) throws {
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
