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
import CoreImage
import CortaIPC
import CoreVideo
import Foundation
import IOSurface
import Metal
import ObjectiveC
import os
import QuartzCore
import SwiftUI

/// Stable bridge owned by `SimulatorSidebarViewController` so live stream ticks
/// update the `CAMetalLayer` without invalidating SwiftUI state.
@MainActor
final class SimulatorLiveDisplayController {
    let renderer = SimulatorMetalRenderer()
    private weak var surfaceView: SimulatorMetalSurfaceView?

    var isMetalAvailable: Bool {
        renderer.isAvailable
    }

    func attach(_ view: SimulatorMetalSurfaceView) {
        surfaceView = view
        view.renderer = renderer
    }

    func update(surface: IOSurface?) {
        renderer.update(surface: surface)
    }

    func notifyFrame() {
        renderer.notifyFrame()
    }

    func setPaused(_ paused: Bool) {
        renderer.setPaused(paused)
    }

    func captureCurrentSnapshotImage() -> NSImage? {
        renderer.captureCurrentSnapshotImage()
    }
}

/// Hardware-accelerated `CAMetalLayer` view presenting a simulator `IOSurface`
/// upright in portrait space so SwiftUI can rotate the entire chassis smoothly.
@MainActor
final class SimulatorMetalSurfaceView: NSView {
    var renderer: SimulatorMetalRenderer? {
        didSet {
            renderer?.attach(layer: metalLayer)
            renderer?.updateDrawableSize(currentDrawableSize)
        }
    }

    var metalLayer: CAMetalLayer? {
        layer as? CAMetalLayer
    }

    /// SwiftUI supplies the fitted screen in physical pixels, including
    /// magnification. Re-rounding the AppKit frame in points can add a row.
    var requestedPixelSize: CGSize = .zero
    var usesHighQualityScaling = false

    var currentDrawableSize: CGSize {
        if requestedPixelSize.width > 0, requestedPixelSize.height > 0 { return requestedPixelSize }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return CGSize(width: max(0, (bounds.width * scale).rounded()),
                      height: max(0, (bounds.height * scale).rounded()))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // CAMetalLayer presents drawables itself. Asking AppKit to redraw only
        // on setNeedsDisplay leaves the last CPU snapshot on screen.
        layerContentsRedrawPolicy = .never
        configureMetalLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureMetalLayer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        configureMetalLayer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        configureMetalLayer()
    }

    override func layout() {
        super.layout()
        configureMetalLayer()
    }

    func refreshDrawableSize() {
        configureMetalLayer()
    }

    // A live device already buffers frames upstream. Limit additional
    // queued drawables here. Keep the diagnostic override for comparisons.
    private static let drawableCount = DiagnosticsEnvironment.maxDrawables() ?? 2

    private func configureMetalLayer() {
        guard let metalLayer else { return }
        if metalLayer.device == nil {
            metalLayer.device = renderer?.device ?? MTLCreateSystemDefaultDevice()
        }
        metalLayer.pixelFormat = .bgra8Unorm
        // Switch to a writable drawable only for downsampling.
        let filterChanged = metalLayer.framebufferOnly == usesHighQualityScaling
        if filterChanged { metalLayer.framebufferOnly = !usesHighQualityScaling }
        metalLayer.isOpaque = true
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = Self.drawableCount
        metalLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let drawableSize = currentDrawableSize
        if metalLayer.drawableSize != drawableSize, drawableSize.width >= 1, drawableSize.height >= 1 {
            metalLayer.drawableSize = drawableSize
        }
        renderer?.updateDrawableSize(drawableSize, force: filterChanged)
    }
}

/// SwiftUI wrapper embedding `SimulatorMetalSurfaceView`.
struct SimulatorLiveDisplayView: NSViewRepresentable {
    let controller: SimulatorLiveDisplayController
    let pixelSize: CGSize
    let usesHighQualityScaling: Bool

    func makeNSView(context: Context) -> SimulatorMetalSurfaceView {
        let view = SimulatorMetalSurfaceView(frame: .zero)
        view.requestedPixelSize = pixelSize
        view.usesHighQualityScaling = usesHighQualityScaling
        view.refreshDrawableSize()
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: SimulatorMetalSurfaceView, context: Context) {
        nsView.requestedPixelSize = pixelSize
        nsView.usesHighQualityScaling = usesHighQualityScaling
        if nsView.renderer !== controller.renderer { controller.attach(nsView) }
        nsView.refreshDrawableSize()
    }
}
