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
import Metal
import MetalPerformanceShaders
import Testing

@testable import Corta

@MainActor
struct SimulatorPreviewFeedbackTests {
    @Test(.enabled(if: MTLCreateSystemDefaultDevice().map { MPSSupportsMTLDevice($0) } == true,
                   "Requires Metal Performance Shaders"), arguments: [false, true])
    func denseScreenEdgesStayOpaqueAndKeepTheirColor(android: Bool) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let buffer = try #require(queue.makeCommandBuffer())
        let scaler = try #require(SimulatorFrameScaler(device: device))
        let format: MTLPixelFormat = android ? .rgba8Unorm : .bgra8Unorm
        let input = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: 124, height: 256, mipmapped: false)
        input.usage = .shaderRead
        input.storageMode = .shared
        let source = try #require(device.makeTexture(descriptor: input))
        let pixels = [UInt32](repeating: android ? 0xff0000ff : 0xffff0000, count: 124 * 256)
        source.replace(region: MTLRegionMake2D(0, 0, 124, 256), mipmapLevel: 0, withBytes: pixels, bytesPerRow: 496)
        let output = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 50, height: 104, mipmapped: false)
        output.usage = [.renderTarget, .shaderWrite, .shaderRead]
        output.storageMode = .shared
        let result = try #require(device.makeTexture(descriptor: output))
        try #require(scaler.encode(source, into: result, buffer: buffer, isAndroid: android))
        buffer.commit()
        buffer.waitUntilCompleted()
        try #require(buffer.status == .completed)
        var color = [UInt8](repeating: 0, count: 4)
        for (x, y) in [(0, 0), (49, 103), (25, 52)] {
            result.getBytes(&color, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            #expect(color[0] < 4 && color[1] < 4 && color[2] > 250 && color[3] > 250)
        }
    }

    @Test func captureNameIsOneSafeUniqueComponentIncludingDeviceName() {
        let name = "../测试 / iPad Pro:\n" + String(repeating: "长", count: 300)
        let first = SimulatorTempStorage.desktopCapture(deviceName: name, android: false, video: false)
        let second = SimulatorTempStorage.desktopCapture(deviceName: name, android: false, video: false)
        #expect(first != second)
        #expect(first.deletingLastPathComponent().standardizedFileURL == URL.desktopDirectory.standardizedFileURL)
        #expect(first.lastPathComponent.hasPrefix("Corta-Simulator-测试-iPad-Pro-"))
        #expect(first.lastPathComponent.utf8.count <= 180)
        #expect(first.pathExtension == "png")
        let android = SimulatorTempStorage.desktopCapture(deviceName: "Pixel Fold", android: true, video: true)
        #expect(android.lastPathComponent.hasPrefix("Corta-Android-Pixel-Fold-"))
        #expect(android.pathExtension == "mp4")
        let empty = SimulatorTempStorage.desktopCapture(deviceName: "/..", android: false, video: false)
        #expect(empty.lastPathComponent.hasPrefix("Corta-Simulator-"))
    }

    @Test func useOneDownsampleForHighDensityScreensAndRespectPowerSaver() {
        let native = CGSize(width: 1344, height: 2992)
        let viewport = CGSize(width: 540, height: 1202)
        #expect(SimulatorDeviceStage.shouldDownsample(source: native, output: viewport, powerSaver: false))
        #expect(!SimulatorDeviceStage.shouldDownsample(source: native, output: viewport, powerSaver: true))
        #expect(!SimulatorDeviceStage.shouldDownsample(source: native, output: native, powerSaver: false))
        #expect(!SimulatorDeviceStage.shouldDownsample(source: viewport, output: native, powerSaver: false))
        #expect(!SimulatorDeviceStage.shouldDownsample(source: native, output: .zero, powerSaver: false))
    }

    @Test func slimFrameLeavesMoreSpaceWithoutDistortingTabletOrAlteringDeviceFrame() {
        let panel = CGSize(width: 1640, height: 2360)
        let display = SimulatorDisplaySpec(
            screenID: 1, pixelSize: panel, logicalSize: CGSize(width: 820, height: 1180),
            cornerRadii: .uniform(18), bezelRatio: 59.0 / 820, buttons: [])
        func layout(_ style: SimulatorFrameStyle) -> SimulatorDeviceStageLayout {
            SimulatorDeviceStageLayout(
                panelAspectSize: panel, availableSize: CGSize(width: 540, height: 820),
                isTurned: false, isAndroid: false, isTablet: true, display: display, style: style, backingScale: 2)
        }
        let slim = layout(.compact)
        let device = layout(.device)
        #expect(slim.screenSize.width > device.screenSize.width)
        #expect(slim.bezel <= 8)
        #expect(device.bezel > 30)
        #expect(layout(.screen).bezel == 0)
        #expect(abs(slim.screenSize.width / slim.screenSize.height - panel.width / panel.height) < 0.002)
    }
}
