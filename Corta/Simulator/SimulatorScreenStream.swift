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

/// Connects directly to a booted iOS Simulator's primary `SimScreen` over
/// `CoreSimulator`'s `SimScreenAdapter` XPC proxy to receive zero-copy
/// `IOSurface` framebuffer updates and 60 FPS frame notifications.
///
/// All `ROCKRemoteProxy` calls go through `class_getMethodImplementation` IMPs
/// because remote proxies are not KVC-compliant, and all `@convention(block)`
/// callback types are optional to avoid Swift `@noescape` block traps.
nonisolated final class SimulatorScreenStream: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-stream")

    private typealias ObjGetterIMP = @convention(c) (AnyObject, Selector) -> AnyObject?
    private typealias UInt32GetterIMP = @convention(c) (AnyObject, Selector) -> UInt32
    private typealias UInt64GetterIMP = @convention(c) (AnyObject, Selector) -> UInt64
    private typealias EnumScreensIMP = @convention(c) (
        AnyObject,
        Selector,
        DispatchQueue,
        (@convention(block) (NSArray?, NSError?) -> Void)?
    ) -> Void
    private typealias RegisterCallbacksIMP = @convention(c) (
        AnyObject,
        Selector,
        NSUUID,
        DispatchQueue,
        (@convention(block) () -> Void)?,
        (@convention(block) (IOSurface?, IOSurface?) -> Void)?,
        (@convention(block) (AnyObject?) -> Void)?
    ) -> Void
    private typealias UnregisterCallbacksIMP = @convention(c) (
        AnyObject,
        Selector,
        NSUUID
    ) -> Void

    private struct StreamState {
        var screen: AnyObject?
        var registrationUUID: NSUUID?
        var latestSurface: IOSurface?
        var uiOrientation: UInt32 = 1
        var stopped = false
    }

    let udid: String
    private let streamQueue: DispatchQueue
    private let lock = NSLock()
    private var state = StreamState()
    private let onSurfaceUpdate: @Sendable (IOSurface?, UInt32) -> Void
    private let onFrame: @Sendable () -> Void
    private let onOrientationChange: @Sendable (UInt32) -> Void
    private let onFailure: @Sendable (String) -> Void

    init(
        udid: String,
        onSurfaceUpdate: @escaping @Sendable (IOSurface?, UInt32) -> Void,
        onFrame: @escaping @Sendable () -> Void,
        onOrientationChange: @escaping @Sendable (UInt32) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.udid = udid.uppercased()
        self.streamQueue = DispatchQueue(
            label: "dev.noahqin.Corta.sim-stream.\(udid.prefix(8))",
            qos: .userInteractive)
        self.onSurfaceUpdate = onSurfaceUpdate
        self.onFrame = onFrame
        self.onOrientationChange = onOrientationChange
        self.onFailure = onFailure
    }

    deinit {
        stop()
    }

    func start() {
        let udid = self.udid
        streamQueue.async { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ self.state.stopped }) { return }
            do {
                try self.connect(udid: udid)
            } catch {
                let message = (error as? CortaIPCError)?.message ?? error.localizedDescription
                Self.logger.error("Screen stream failed for \(udid, privacy: .public): \(message, privacy: .public)")
                if !self.lock.withLock({ self.state.stopped }) {
                    self.onFailure(message)
                }
            }
        }
    }

    func stop() {
        let target: (AnyObject, NSUUID)? = lock.withLock {
            state.stopped = true
            guard let screen = state.screen, let uuid = state.registrationUUID else {
                state.screen = nil
                state.registrationUUID = nil
                state.latestSurface = nil
                return nil
            }
            state.screen = nil
            state.registrationUUID = nil
            state.latestSurface = nil
            return (screen, uuid)
        }
        guard let (screen, uuid) = target else { return }
        let unregSel = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
        guard screen.responds(to: unregSel) else { return }
        let unregIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: screen), unregSel),
            to: UnregisterCallbacksIMP.self)
        unregIMP(screen, unregSel, uuid)
        Self.logger.info("Unregistered screen stream for \(self.udid, privacy: .public)")
    }

    private func connect(udid: String) throws {
        let device = try SimulatorHIDBridge.shared.resolvedDevice(for: udid)

        let ioSel = NSSelectorFromString("io")
        guard device.responds(to: ioSel),
            let io = unsafeBitCast(
                class_getMethodImplementation(type(of: device), ioSel),
                to: ObjGetterIMP.self)(device, ioSel)
        else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "Simulator device IO interface is unavailable.")
        }

        let portsSel = NSSelectorFromString("ioPorts")
        guard io.responds(to: portsSel),
            let rawPorts = unsafeBitCast(
                class_getMethodImplementation(type(of: io), portsSel),
                to: ObjGetterIMP.self)(io, portsSel) as? [AnyObject]
        else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "Simulator IO ports are unavailable.")
        }

        let descSel = NSSelectorFromString("descriptor")
        let enumSel = NSSelectorFromString("enumerateScreensWithCompletionQueue:completionHandler:")
        var adapter: AnyObject?
        for port in rawPorts where port.responds(to: descSel) {
            if let desc = unsafeBitCast(
                class_getMethodImplementation(type(of: port), descSel),
                to: ObjGetterIMP.self)(port, descSel),
                desc.responds(to: enumSel)
            {
                adapter = desc
                break
            }
        }
        guard let adapter else {
            throw CortaIPCError(code: "STREAM_UNAVAILABLE", message: "SimScreenAdapter port was not found.")
        }

        let enumIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: adapter), enumSel),
            to: EnumScreensIMP.self)

        enumIMP(adapter, enumSel, streamQueue) { [weak self] screens, error in
            guard let self else { return }
            if self.lock.withLock({ self.state.stopped }) { return }
            if let error {
                Self.logger.error(
                    "enumerateScreens failed for \(udid, privacy: .public): \(error.localizedDescription, privacy: .public)")
                self.onFailure(error.localizedDescription)
                return
            }
            guard let list = screens as? [AnyObject], !list.isEmpty else {
                self.onFailure("No simulator screens were reported.")
                return
            }

            let propsSel = NSSelectorFromString("screenProperties")
            let screenTypeSel = NSSelectorFromString("screenType")
            let screenIDSel = NSSelectorFromString("screenID")
            let orientSel = NSSelectorFromString("uiOrientation")

            var chosen: AnyObject?
            var chosenType: UInt64 = .max
            var chosenProps: AnyObject?
            var initialOrientation: UInt32 = 1
            for candidate in list {
                let props = candidate.responds(to: propsSel)
                    ? unsafeBitCast(
                        class_getMethodImplementation(type(of: candidate), propsSel),
                        to: ObjGetterIMP.self)(candidate, propsSel)
                    : nil
                let screenType: UInt64 = {
                    guard let props, props.responds(to: screenTypeSel) else { return .max }
                    return unsafeBitCast(
                        class_getMethodImplementation(type(of: props), screenTypeSel),
                        to: UInt64GetterIMP.self)(props, screenTypeSel)
                }()
                if screenType == 0 {
                    chosen = candidate
                    chosenType = screenType
                    chosenProps = props
                    if let props, props.responds(to: orientSel) {
                        initialOrientation = unsafeBitCast(
                            class_getMethodImplementation(type(of: props), orientSel),
                            to: UInt32GetterIMP.self)(props, orientSel)
                    }
                    break
                }
            }
            let screen = chosen ?? list[0]
            if chosen == nil,
                screen.responds(to: propsSel),
                let props = unsafeBitCast(
                    class_getMethodImplementation(type(of: screen), propsSel),
                    to: ObjGetterIMP.self)(screen, propsSel)
            {
                chosenProps = props
                if props.responds(to: screenTypeSel) {
                    chosenType = unsafeBitCast(
                        class_getMethodImplementation(type(of: props), screenTypeSel),
                        to: UInt64GetterIMP.self)(props, screenTypeSel)
                }
                if props.responds(to: orientSel) {
                    initialOrientation = unsafeBitCast(
                        class_getMethodImplementation(type(of: props), orientSel),
                        to: UInt32GetterIMP.self)(props, orientSel)
                }
            }

            if let props = chosenProps {
                let touchTarget: UInt32?
                if chosenType == 1 || chosenType == 2 {
                    touchTarget = 0x1
                } else if props.responds(to: screenIDSel) {
                    let screenID = unsafeBitCast(
                        class_getMethodImplementation(type(of: props), screenIDSel),
                        to: UInt32GetterIMP.self)(props, screenIDSel)
                    touchTarget = screenID | 0x4000_0000
                } else {
                    touchTarget = nil
                }
                if let touchTarget {
                    SimulatorHIDBridge.shared.setTouchTarget(touchTarget, for: udid)
                    Self.logger.info(
                        "Computed universal touch target for \(udid, privacy: .public): 0x\(String(touchTarget, radix: 16), privacy: .public) (screenType=\(chosenType))")
                }
            }

            self.registerCallbacks(on: screen, initialOrientation: initialOrientation)
        }
    }

    private func registerCallbacks(on screen: AnyObject, initialOrientation: UInt32) {
        let regSel = NSSelectorFromString(
            "registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:")
        guard screen.responds(to: regSel) else {
            onFailure("SimScreen does not support registerScreenCallbacks.")
            return
        }

        let uuid = NSUUID()
        let shouldProceed = lock.withLock { () -> Bool in
            guard !state.stopped else { return false }
            state.screen = screen
            state.registrationUUID = uuid
            state.uiOrientation = initialOrientation
            return true
        }
        guard shouldProceed else { return }

        let regIMP = unsafeBitCast(
            class_getMethodImplementation(type(of: screen), regSel),
            to: RegisterCallbacksIMP.self)
        let orientSel = NSSelectorFromString("uiOrientation")

        regIMP(
            screen,
            regSel,
            uuid,
            streamQueue,
            { [weak self] in
                guard let self, !self.lock.withLock({ self.state.stopped }) else { return }
                self.onFrame()
            },
            { [weak self] unmasked, masked in
                guard let self else { return }
                let surface = masked ?? unmasked
                let orientation = self.lock.withLock { () -> UInt32? in
                    guard !self.state.stopped else { return nil }
                    self.state.latestSurface = surface
                    return self.state.uiOrientation
                }
                guard let orientation else { return }
                self.onSurfaceUpdate(surface, orientation)
            },
            { [weak self] props in
                guard let self, let props, props.responds(to: orientSel) else { return }
                let orientation = unsafeBitCast(
                    class_getMethodImplementation(type(of: props), orientSel),
                    to: UInt32GetterIMP.self)(props, orientSel)
                let changed = self.lock.withLock { () -> Bool in
                    guard !self.state.stopped, self.state.uiOrientation != orientation else { return false }
                    self.state.uiOrientation = orientation
                    return true
                }
                if changed {
                    self.onOrientationChange(orientation)
                }
            }
        )
        Self.logger.info("Connected live IOSurface stream for \(self.udid, privacy: .public) (orientation=\(initialOrientation))")
    }
}

// MARK: - Zero-Copy Metal Renderer & View

/// Thread-safe renderer driving a `CAMetalLayer` directly from a zero-copy
/// `MTLTexture` backed by the simulator's `IOSurface`, keeping 60–120 FPS
/// presentation completely off SwiftUI and CoreImage.
nonisolated final class SimulatorMetalRenderer: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-stream")

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct RenderUniforms {
        float2 texelSize;
        float2 pixelScale;
    };

    vertex VertexOut simVertex(uint vid [[vertex_id]]) {
        float2 positions[3] = {
            float2(-1.0,  1.0),
            float2( 3.0,  1.0),
            float2(-1.0, -3.0)
        };
        float2 baseUVs[3] = {
            float2(0.0, 0.0),
            float2(2.0, 0.0),
            float2(0.0, 2.0)
        };
        VertexOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.uv = baseUVs[vid];
        return out;
    }

    fragment float4 simFragment(
        VertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]],
        constant RenderUniforms& u [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        if (max(u.pixelScale.x, u.pixelScale.y) <= 1.15) {
            float4 c = tex.sample(s, in.uv);
            return float4(c.rgb * c.a, 1.0);
        }

        int tapsX = u.pixelScale.x <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.x * 0.6)), 2, 4);
        int tapsY = u.pixelScale.y <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.y * 0.6)), 2, 4);
        float2 footprint = u.pixelScale * u.texelSize;
        float2 stepUV = float2(
            tapsX > 1 ? footprint.x / float(tapsX) : 0.0,
            tapsY > 1 ? footprint.y / float(tapsY) : 0.0
        );
        float2 startUV = in.uv - 0.5 * float2(float(tapsX - 1), float(tapsY - 1)) * stepUV;

        float3 accum = float3(0.0);
        for (int y = 0; y < tapsY; ++y) {
            for (int x = 0; x < tapsX; ++x) {
                float2 sampleUV = startUV + float2(float(x), float(y)) * stepUV;
                float4 c = tex.sample(s, sampleUV);
                accum += c.rgb * c.a;
            }
        }
        float3 rgb = accum / float(tapsX * tapsY);
        return float4(rgb, 1.0);
    }
    """

    private struct RenderUniforms {
        var texelSize: SIMD2<Float>
        var pixelScale: SIMD2<Float>
    }

    private struct RenderState {
        var surface: IOSurface?
        var cachedTexture: MTLTexture?
        var cachedSurfaceID: IOSurfaceID = 0
        var cachedWidth = 0
        var cachedHeight = 0
        var cachedPixelFormat: MTLPixelFormat = .bgra8Unorm
        var lastSeed: UInt32 = 0
        var drawableSize: CGSize = .zero
        var needsRender = false
        var isRendering = false
        var paused = false
        var layer: CAMetalLayer?
    }

    private static let snapshotCIContext = CIContext(
        options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let pipelineState: MTLRenderPipelineState?
    private let renderQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-metal", qos: .userInteractive)
    private let lock = NSLock()
    private var state = RenderState()

    var isAvailable: Bool {
        device != nil && commandQueue != nil && pipelineState != nil
    }

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        self.pipelineState = device.flatMap { Self.makePipelineState(device: $0) }
    }

    /// iOS simulator surfaces are BGRA. Android frames stay RGBA so the
    /// screenshot buffer can be copied without a channel swap.
    static func textureFormat(for surface: IOSurface) -> MTLPixelFormat {
        surface.pixelFormat == kCVPixelFormatType_32RGBA ? .rgba8Unorm : .bgra8Unorm
    }

    private static func makePipelineState(device: MTLDevice) -> MTLRenderPipelineState? {
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            guard let vertexFn = library.makeFunction(name: "simVertex"),
                let fragmentFn = library.makeFunction(name: "simFragment")
            else {
                logger.error("Failed to locate simVertex/simFragment in compiled Metal library")
                return nil
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            logger.error("Failed to compile simulator Metal pipeline: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func setPaused(_ paused: Bool) {
        let shouldRender = lock.withLock { () -> Bool in
            state.paused = paused
            guard !paused else { return false }
            return state.surface != nil && state.drawableSize.width >= 1 && state.drawableSize.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    func attach(layer: CAMetalLayer?) {
        let shouldRender = lock.withLock { () -> Bool in
            state.layer = layer
            return !state.paused && state.surface != nil && state.drawableSize.width >= 1 && state.drawableSize.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    func updateDrawableSize(_ size: CGSize) {
        let shouldRender = lock.withLock { () -> Bool in
            let rounded = CGSize(width: max(0, size.width.rounded()), height: max(0, size.height.rounded()))
            guard state.drawableSize != rounded else { return false }
            state.drawableSize = rounded
            return !state.paused && state.surface != nil && rounded.width >= 1 && rounded.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    func update(surface: IOSurface?) {
        let shouldRender = lock.withLock { () -> Bool in
            state.surface = surface
            if surface == nil {
                state.cachedTexture = nil
                state.cachedSurfaceID = 0
                state.cachedWidth = 0
                state.cachedHeight = 0
                state.lastSeed = 0
                return false
            }
            return !state.paused && state.drawableSize.width >= 1 && state.drawableSize.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    func notifyFrame() {
        scheduleRender(force: false)
    }

    func captureCurrentSnapshotImage(maxLongEdge: CGFloat = 900) -> NSImage? {
        guard let surface = lock.withLock({ state.surface }) else { return nil }
        var ciImage = CIImage(ioSurface: surface)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let longEdge = max(extent.width, extent.height)
        if longEdge > maxLongEdge {
            let scale = maxLongEdge / longEdge
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let targetExtent = ciImage.extent.integral
        guard targetExtent.width > 0, targetExtent.height > 0,
            let cgImage = Self.snapshotCIContext.createCGImage(ciImage, from: targetExtent)
        else { return nil }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: extent.width, height: extent.height))
    }

    private func scheduleRender(force: Bool) {
        let shouldLaunch = lock.withLock { () -> Bool in
            guard !state.paused,
                let surface = state.surface,
                state.layer != nil,
                state.drawableSize.width >= 1,
                state.drawableSize.height >= 1
            else { return false }
            if !force, IOSurfaceGetSeed(surface) == state.lastSeed {
                return false
            }
            state.needsRender = true
            guard !state.isRendering else { return false }
            state.isRendering = true
            return true
        }
        guard shouldLaunch else { return }

        renderQueue.async { [weak self] in
            self?.renderLoop()
        }
    }

    private func renderLoop() {
        while true {
            let snapshot = lock.withLock { () -> (IOSurface, CAMetalLayer, MTLTexture?)? in
                guard state.needsRender else {
                    state.isRendering = false
                    return nil
                }
                state.needsRender = false
                guard let surface = state.surface,
                    let layer = state.layer,
                    state.drawableSize.width >= 1,
                    state.drawableSize.height >= 1
                else {
                    state.isRendering = false
                    return nil
                }
                let surfaceID = IOSurfaceGetID(surface)
                let width = surface.width
                let height = surface.height
                let pixelFormat = Self.textureFormat(for: surface)
                let reusable = (state.cachedSurfaceID == surfaceID
                    && state.cachedWidth == width
                    && state.cachedHeight == height
                    && state.cachedPixelFormat == pixelFormat)
                    ? state.cachedTexture
                    : nil
                return (surface, layer, reusable)
            }
            guard let (surface, layer, reusableTexture) = snapshot else {
                return
            }
            renderOneFrame(
                surface: surface,
                layer: layer,
                reusableTexture: reusableTexture)
        }
    }

    private func renderOneFrame(
        surface: IOSurface,
        layer: CAMetalLayer,
        reusableTexture: MTLTexture?
    ) {
        guard let device, let commandQueue, let pipelineState else { return }

        let texture: MTLTexture
        if let reusableTexture {
            texture = reusableTexture
        } else {
            let pixelFormat = Self.textureFormat(for: surface)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat,
                width: surface.width,
                height: surface.height,
                mipmapped: false)
            descriptor.usage = [.shaderRead]
            guard let created = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
                Self.logger.error("Failed to wrap simulator IOSurface as a Metal texture")
                return
            }
            let surfaceID = IOSurfaceGetID(surface)
            let width = surface.width
            let height = surface.height
            lock.withLock {
                if state.surface === surface {
                    state.cachedTexture = created
                    state.cachedSurfaceID = surfaceID
                    state.cachedWidth = width
                    state.cachedHeight = height
                    state.cachedPixelFormat = pixelFormat
                }
            }
            texture = created
        }

        // Capture the seed before encoding so a concurrent update arriving
        // mid-frame is not swallowed as already rendered.
        let seed = IOSurfaceGetSeed(surface)

        guard let drawable = layer.nextDrawable(),
            let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return
        }

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = drawable.texture
        passDescriptor.colorAttachments[0].loadAction = .dontCare
        passDescriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }
        var uniforms = RenderUniforms(
            texelSize: SIMD2<Float>(
                1.0 / Float(max(1, texture.width)),
                1.0 / Float(max(1, texture.height))),
            pixelScale: SIMD2<Float>(
                Float(texture.width) / Float(max(1, drawable.texture.width)),
                Float(texture.height) / Float(max(1, drawable.texture.height))))
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
        lock.withLock {
            if state.surface === surface {
                state.lastSeed = seed
            }
        }
    }
}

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
        renderer.attach(layer: view.metalLayer)
        renderer.updateDrawableSize(view.currentDrawableSize)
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

    var currentDrawableSize: CGSize {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        return CGSize(width: max(0, bounds.width * scale), height: max(0, bounds.height * scale))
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

    private func configureMetalLayer() {
        guard let metalLayer else { return }
        if metalLayer.device == nil {
            metalLayer.device = renderer?.device ?? MTLCreateSystemDefaultDevice()
        }
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = 3
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let drawableSize = CGSize(
            width: max(0, (bounds.width * scale).rounded()),
            height: max(0, (bounds.height * scale).rounded()))
        if metalLayer.drawableSize != drawableSize, drawableSize.width >= 1, drawableSize.height >= 1 {
            metalLayer.drawableSize = drawableSize
        }
        renderer?.updateDrawableSize(drawableSize)
    }
}

/// SwiftUI wrapper embedding `SimulatorMetalSurfaceView`.
struct SimulatorLiveDisplayView: NSViewRepresentable {
    let controller: SimulatorLiveDisplayController

    func makeNSView(context: Context) -> SimulatorMetalSurfaceView {
        let view = SimulatorMetalSurfaceView(frame: .zero)
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: SimulatorMetalSurfaceView, context: Context) {
        if nsView.renderer !== controller.renderer {
            controller.attach(nsView)
        } else {
            nsView.refreshDrawableSize()
        }
    }
}
