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
import QuartzCore
@preconcurrency import ScreenCaptureKit
import Testing

@testable import Corta

extension SimulatorMotionTests {
    @Test func tabletScreenEdgesStayOnBackingPixelsAfterRotation() {
        let panel = CGSize(width: 2064, height: 2752)
        let display = SimulatorDeviceChromeProfile.defaultTablet.display(matching: panel)
        for scale: CGFloat in [1, 2] {
            for turned in [false, true] {
                for width: CGFloat in [478, 484.5, 557.5, 602, 717, 851.5] {
                    let layout = SimulatorDeviceStageLayout(
                        panelAspectSize: panel, availableSize: CGSize(width: width, height: 673.5),
                        isTurned: turned, isAndroid: false, isTablet: true,
                        display: display, backingScale: scale)
                    let size = layout.screenSize
                    let pixels = layout.pixelSize(scale: scale)
                    #expect(size.width * scale == pixels.width)
                    #expect(size.height * scale == pixels.height)
                    let x = layout.center.x * scale - (turned ? pixels.height : pixels.width) / 2
                    let y = layout.center.y * scale - (turned ? pixels.width : pixels.height) / 2
                    #expect(x == x.rounded() && y == y.rounded())
                    #expect(layout.pixelSize(scale: scale * 2).height == pixels.height * 2)
                }
            }
        }
    }

    @MainActor @Test func tabletQuarterTurnsKeepBothTheHostAndTheTouchOverlayAligned() {
        let panel = CGSize(width: 1668, height: 2420)
        let display = SimulatorDeviceChromeProfile.defaultTablet.display(matching: panel)
        for scale: CGFloat in [1, 2] {
            // Recreate the 725 x 1052 backing pixels from the landscape trace.
            let viewport = CGSize(width: 1052 / scale + 12, height: 733.5 + 12)
            let layout = SimulatorDeviceStageLayout(
                panelAspectSize: panel, availableSize: viewport, isTurned: true,
                isAndroid: false, isTablet: true, display: display, style: .screen, backingScale: scale)
            let size = layout.screenSize
            let pixels = layout.pixelSize(scale: scale)
            #expect(abs(pixels.width - 725) + abs(pixels.height - 1052) == 1)
            let hostX = (layout.center.x - size.width / 2) * scale
            let hostY = (layout.center.y - size.height / 2) * scale
            #expect(hostX == hostX.rounded() && hostY == hostY.rounded())
            let left = hostX.rounded() + (pixels.width - pixels.height) / 2
            let top = hostY.rounded() + (pixels.height - pixels.width) / 2
            #expect(left == left.rounded() && top == top.rounded())
            let overlay = SimulatorTouchOverlayView(screenSize: size, onTouch: nil)
            for pose in [SimctlManager.PhysicalOrientation.landscapeRight, .landscapeLeft] {
                let angle = SimulatorSidebarViewController.canonicalDegrees(for: pose) * .pi / 180
                let turn = CGAffineTransform(rotationAngle: angle)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let fraction: CGFloat = pose == .landscapeRight ? 0.25 : 0.75
                let screen = CGPoint(x: left + fraction * pixels.height, y: top + fraction * pixels.width)
                let offset = CGPoint(x: screen.x / scale - layout.center.x, y: screen.y / scale - layout.center.y)
                let local = offset.applying(turn.inverted())
                let normalized = overlay.normalized(CGPoint(x: local.x + center.x, y: local.y + center.y))
                let route = SimulatorIntegratedPanel(id: 1, type: 0, orientation: pose.rawValue, lit: true)
                let touch = route.digitizerPoint(normalized, surfaceLocal: true)
                #expect(abs(touch.x - 0.25) < 1e-8 && abs(touch.y - 0.75) < 1e-8)
            }
        }
    }

    @MainActor @Test func phonePixelsAndTouchShareTheRotatedScreen() {
        let panel = CGSize(width: 1260, height: 2736)
        let display = SimulatorDeviceChromeProfile.defaultPhone.display(matching: panel)
        for scale: CGFloat in [1, 2] {
            let poses: [SimctlManager.PhysicalOrientation] = [
                .portrait, .landscapeRight, .portraitUpsideDown, .landscapeLeft,
            ]
            for pose in poses {
                let layout = SimulatorDeviceStageLayout(
                    panelAspectSize: panel, availableSize: CGSize(width: 594.5, height: 733.5),
                    isTurned: pose.isLandscape, isAndroid: false, isTablet: false,
                    display: display, backingScale: scale)
                let size = layout.screenSize
                let pixels = layout.pixelSize(scale: scale)
                let width = pose.isLandscape ? size.height : size.width
                let height = pose.isLandscape ? size.width : size.height
                let x = (layout.center.x - width / 2) * scale
                let y = (layout.center.y - height / 2) * scale
                #expect(x == x.rounded() && y == y.rounded())
                #expect(size.width * scale == pixels.width && size.height * scale == pixels.height)
                #expect(layout.pixelSize(scale: scale * 2).width == pixels.width * 2)
                let overlay = SimulatorTouchOverlayView(screenSize: size, bezelPadding: layout.bezel, onTouch: nil)
                let local = overlay.normalized(CGPoint(x: size.width / 4, y: size.height * 0.75))
                let route = SimulatorIntegratedPanel(id: 1, type: 0, orientation: pose.rawValue, lit: true)
                #expect(route.digitizerPoint(local, surfaceLocal: true) == CGPoint(x: 0.25, y: 0.75))
            }
        }
    }

    /// Run against a booted, disposable portrait iPad showing Settings or CortaProbe.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_TABLET"] != nil))
    func tabletDisplay() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_TABLET"])
        let devices = try await SimctlManager.listDevices()
        let device = try #require(devices.first {
            $0.udid == id && $0.name.hasPrefix("Corta-Isolated-iPad-") && $0.state == "Booted"
        })
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        window.setContentSize(CGSize(width: 520, height: 820))
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await Task.sleep(for: .seconds(3))
        try #require(sidebar.model.hasLiveStream && sidebar.model.chromeProfile.isTablet)
        try #require(sidebar.screenStream?.confirmedPanel?.deviceOrientation == .portrait)
        try await checkTablet(sidebar, window, name: "portrait")
        sidebar.model.zoom = 2
        try await checkTablet(sidebar, window, name: "zoom")
        sidebar.model.zoom = 1
        window.setContentSize(CGSize(width: 537.5, height: 818.5))
        try await checkTablet(sidebar, window, name: "resize")
        window.setContentSize(CGSize(width: 600, height: 820))
        sidebar.rotateDevice(.right)
        await sidebar.rotationTask?.value
        try await checkTablet(sidebar, window, name: "landscape")
        #expect(sidebar.model.orientation == .landscapeRight)
        sidebar.rotateDevice(.left)
        await sidebar.rotationTask?.value
        try await checkTablet(sidebar, window, name: "restored")
        #expect(sidebar.model.orientation == .portrait)
    }

    @MainActor private func checkTablet(
        _ sidebar: SimulatorSidebarViewController, _ window: NSWindow, name: String
    ) async throws {
        try await Task.sleep(for: .milliseconds(950))
        let root = try #require(window.contentView)
        let view = try #require(Self.tabletSurface(root))
        let layer = try #require(view.metalLayer)
        let native = sidebar.model.liveSurfaceSize
        let frame = window.convertToBacking(view.convert(view.bounds, to: nil))
        let screen = try #require(window.screen)
        let screenRect = window.convertToScreen(view.convert(view.bounds, to: nil))
        let physical = screen.convertRectToBacking(screenRect)
        let clipped = window.convertToBacking(view.convert(view.visibleRect, to: nil))
        try #require(window.occlusionState.contains(.visible) && !clipped.isEmpty)
        try #require(native.width > 0 && native.height > 0 && sidebar.liveDisplayController.renderer.hasPresented)
        print("Corta iPad screen", physical, "visible", clipped, "scale", window.backingScaleFactor)
        for edge in [physical.minX, physical.maxX, physical.minY, physical.maxY] {
            #expect(abs(edge - edge.rounded()) < 0.001)
        }
        print("Corta iPad", name, "source", native, "frame", frame, "layer", layer.drawableSize,
              "bounds", view.bounds, "magnification", view.enclosingScrollView?.magnification ?? 0)
        #expect(layer.drawableSize == view.requestedPixelSize)
        #expect(!layer.framebufferOnly)
        let turned = sidebar.model.orientation.isLandscape
        let visibleSize = turned ? CGSize(width: frame.height, height: frame.width) : frame.size
        if visibleSize.width <= native.width && visibleSize.height <= native.height {
            #expect(layer.drawableSize == visibleSize)
        }
        if ProcessInfo.processInfo.environment["CORTA_TEST_CAPTURE"] == "1" {
            try await Self.save(Self.capture(window), name: "ipad-\(name)")
            if name == "landscape" {
                let id = try #require(sidebar.model.device?.udid)
                let image = try await SimctlManager.screenPNG(udid: id)
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Corta-ipad-reference-\(UUID()).png")
                try image.write(to: file, options: .withoutOverwriting)
                print("Corta fixture", file.path)
            }
        } else if SimulatorFrameTrace.enabled {
            let start = CACurrentMediaTime()
            try await Task.sleep(for: .seconds(5))
            print("Corta interval", name, start, CACurrentMediaTime())
        }
    }

    @MainActor private static func tabletSurface(_ view: NSView) -> SimulatorMetalSurfaceView? {
        if let surface = view as? SimulatorMetalSurfaceView { return surface }
        for child in view.subviews {
            if let surface = tabletSurface(child) { return surface }
        }
        return nil
    }
}
