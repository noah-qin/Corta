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

// MARK: - Zero-Copy Metal Renderer & View

/// Thread-safe renderer driving a `CAMetalLayer` directly from a zero-copy
/// `MTLTexture` backed by the simulator's `IOSurface`, keeping 60–120 FPS
/// presentation completely off SwiftUI and CoreImage.
nonisolated final class SimulatorMetalRenderer: @unchecked Sendable {
    static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "simulator-stream")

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
        float footprintScale;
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
        // Preserve exact texels at 1:1. For fractional Android resampling use
        // separable Catmull-Rom with a local clamp to prevent ringing on text.
        float scale = max(u.pixelScale.x, u.pixelScale.y);
        if (u.footprintScale < 1.0 && scale < 1.5 && any(abs(u.pixelScale - 1.0) > 0.001)) {
            float2 px = in.uv / u.texelSize - 0.5;
            float2 t = fract(px), a = 1.0 - t;
            float2 w0 = -0.5 * t * a * a;
            float2 w3 = -0.5 * a * t * t;
            float2 w1 = 1.0 + t * t * (1.5 * t - 2.5);
            float2 w2 = 1.0 - w0 - w1 - w3;
            float2 weights[4] = {w0, w1, w2, w3};
            float3 result = 0.0, lo = 1.0, hi = 0.0;
            for (int y = 0; y < 4; y++) {
                for (int x = 0; x < 4; x++) {
                    float2 uv = (floor(px) + float2(x, y) - 0.5) * u.texelSize;
                    float3 sample = tex.sample(s, uv).rgb;
                    result += sample * weights[x].x * weights[y].y;
                    if (x >= 1 && x <= 2 && y >= 1 && y <= 2) {
                        lo = min(lo, sample);
                        hi = max(hi, sample);
                    }
                }
            }
            return float4(clamp(result, lo, hi), 1.0);
        }
        if (scale <= 1.15) {
            float4 c = tex.sample(s, in.uv);
            return float4(c.rgb * c.a, 1.0);
        }

        int tapsX = u.pixelScale.x <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.x * 0.6)), 2, 4);
        int tapsY = u.pixelScale.y <= 1.15 ? 1 : clamp(int(ceil(u.pixelScale.y * 0.6)), 2, 4);
        float2 footprint = u.pixelScale * u.texelSize * u.footprintScale;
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
        var footprintScale: Float
    }

    private struct RenderState {
        var surface: IOSurface?
        var textures: [(IOSurface, MTLTexture)] = []
        var lease: AndroidFrameLease?
        var session = UUID()
        var lastSeed: UInt32 = 0
        var drawableSize: CGSize = .zero
        var needsRender = false
        var isRendering = false
        var retriedDrawable = false
        var presentationRetries = 0
        var presented = false
        var paused = false
        var layer: CAMetalLayer?
        var layerRevision: UInt64 = 0
    }

    private static let tracePresentation = DiagnosticsEnvironment.simulatorMetrics()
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

    var hasPresented: Bool { lock.withLock { state.presented } }

    func setPaused(_ paused: Bool) {
        let shouldRender = lock.withLock { () -> Bool in
            if paused { state.presentationRetries = 0; state.presented = false }
            state.paused = paused
            guard !paused else { return false }
            return state.surface != nil && state.drawableSize.width >= 1 && state.drawableSize.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    func attach(layer: CAMetalLayer?) {
        // Releasing a layer can synchronously call every outstanding
        // presentation handler. Keep the previous layer alive past the lock.
        let previous = lock.withLock { () -> CAMetalLayer? in
            let previous = state.layer
            if previous !== layer {
                state.layer = layer
                state.layerRevision &+= 1
                state.presented = false
                state.presentationRetries = 0
            }
            return previous
        }
        withExtendedLifetime(previous) {
            if layer != nil, previous !== layer { scheduleRender(force: true) }
        }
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

    @discardableResult
    func beginSession() -> UUID {
        lock.withLock {
            state.session = UUID()
            state.presentationRetries = 0
            state.presented = false
            return state.session
        }
    }

    func update(surface: IOSurface?, lease: AndroidFrameLease? = nil, session: UUID? = nil) {
        let shouldRender = lock.withLock { () -> Bool in
            if let session, state.session != session { return false }
            if let old = state.surface, let surface, old.width != surface.width || old.height != surface.height {
                state.textures.removeAll()
            }
            state.surface = surface
            state.retriedDrawable = false
            state.lease = lease
            if surface == nil {
                state.textures.removeAll()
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
        let (current, lease) = lock.withLock { (state.surface, state.lease) }
        guard let surface = current else { return nil }
        defer { withExtendedLifetime(lease) {} }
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
}

nonisolated extension SimulatorMetalRenderer {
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
            if Self.tracePresentation { SimulatorFrameTrace.event("source \(CACurrentMediaTime())") }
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

    private struct PendingRender {
        let surface: IOSurface
        let layer: CAMetalLayer
        let texture: MTLTexture?
        let lease: AndroidFrameLease?
        let session: UUID
    }

    private func renderLoop() {
        while true {
            let snapshot = lock.withLock { () -> PendingRender? in
                guard !state.paused, state.needsRender else {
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
                let reusable = state.textures.first { $0.0 === surface }?.1
                return PendingRender(surface: surface, layer: layer, texture: reusable,
                                 lease: state.lease, session: state.session)
            }
            guard let snapshot else { return }
            renderOneFrame(
                surface: snapshot.surface,
                layer: snapshot.layer,
                reusableTexture: snapshot.texture,
                lease: snapshot.lease, session: snapshot.session)
        }
    }

    private func renderOneFrame(
        surface: IOSurface,
        layer: CAMetalLayer,
        reusableTexture: MTLTexture?, lease: AndroidFrameLease?, session: UUID
    ) {
        guard let device, let commandQueue, let pipelineState else { return }

        guard let texture = reusableTexture ?? wrap(surface, device: device, limit: lease == nil ? 4 : 3) else {
            return
        }

        // Capture the seed before encoding so a concurrent update arriving
        // mid-frame is not swallowed as already rendered.
        let seed = IOSurfaceGetSeed(surface)

        guard let drawable = layer.nextDrawable() else {
            let retry = lock.withLock { () -> UUID? in
                guard state.surface === surface, !state.paused, !state.retriedDrawable else { return nil }
                state.retriedDrawable = true
                return state.session
            }
            if let retry {
                renderQueue.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
                    guard let self, self.lock.withLock({ self.state.session == retry }) else { return }
                    self.scheduleRender(force: true)
                }
            }
            return
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
            lock.withLock({ state.session == session && state.layer === layer && !state.paused }) else { return }

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = drawable.texture
        passDescriptor.colorAttachments[0].loadAction = .dontCare
        passDescriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return
        }
        // The Android stream is already filtered once by the emulator.
        // Narrow the box for modest reductions. Restore the full footprint
        // at 2x and above to avoid aliasing, and for every iOS frame.
        let scale = max(Float(texture.width) / Float(max(1, drawable.texture.width)),
                        Float(texture.height) / Float(max(1, drawable.texture.height)))
        var uniforms = RenderUniforms(
            texelSize: SIMD2<Float>(
                1.0 / Float(max(1, texture.width)),
                1.0 / Float(max(1, texture.height))),
            pixelScale: SIMD2<Float>(
                Float(texture.width) / Float(max(1, drawable.texture.width)),
                Float(texture.height) / Float(max(1, drawable.texture.height))),
            footprintScale: lease == nil ? 1 : min(1, max(0.78, scale - 1)))
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RenderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        guard let ticket = lock.withLock({ () -> (UInt64, Bool)? in
            guard state.session == session, state.layer === layer, !state.paused else { return nil }
            return (state.layerRevision, !state.presented)
        }) else { return }
        if Self.tracePresentation || ticket.1 {
            observe(drawable, buffer: commandBuffer, received: lease?.received, session: session, ticket: ticket)
        }
        commandBuffer.present(drawable)
        if let lease {
            commandBuffer.addCompletedHandler { _ in withExtendedLifetime(lease) {} }
        }
        commandBuffer.commit()
        lock.withLock {
            if state.session == session, state.surface === surface {
                state.retriedDrawable = false
                state.lastSeed = seed
            }
        }
    }

    private func observe(
        _ drawable: CAMetalDrawable, buffer: MTLCommandBuffer, received: TimeInterval?,
        session: UUID, ticket: (layerRevision: UInt64, first: Bool)
    ) {
        let submitted = CACurrentMediaTime()
        let platform = received == nil ? "ios" : "android"
        if Self.tracePresentation {
            if let received { SimulatorFrameTrace.event("map \(received) \(submitted)") }
            buffer.addCompletedHandler { completed in
                let times = "\(completed.gpuStartTime) \(completed.gpuEndTime)"
                SimulatorFrameTrace.event("gpu \(platform) \(submitted) \(times)")
            }
        }
        drawable.addPresentedHandler { [weak self] displayed in
            let time = displayed.presentedTime
            SimulatorFrameTrace.event("frame \(platform) \(submitted) \(time)")
            guard ticket.first else { return }
            // Core Animation may run this handler inline during layer teardown.
            // Never wait for the renderer, or retain its drawable, from here.
            // A continuously animated guest can keep renderLoop on its
            // serial queue for minutes. Acknowledge the first presentation
            // independently so it cannot be starved by subsequent frames.
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                self?.recordPresentation(time, session: session, layerRevision: ticket.layerRevision)
            }
        }
    }

    private func recordPresentation(_ time: CFTimeInterval, session: UUID, layerRevision: UInt64) {
        let retry = lock.withLock {
            guard state.session == session, state.layerRevision == layerRevision,
                  !state.paused, !state.presented else { return false }
            if time > 0 {
                state.presented = true
                return false
            }
            state.presentationRetries += 1
            return state.presentationRetries <= 4
        }
        if retry {
            renderQueue.asyncAfter(deadline: .now() + .milliseconds(32)) { [weak self] in
                guard let self, self.lock.withLock({
                    self.state.session == session && self.state.layerRevision == layerRevision && !self.state.presented
                }) else { return }
                self.scheduleRender(force: true)
            }
        }
    }

    private func wrap(_ surface: IOSurface, device: MTLDevice, limit: Int) -> MTLTexture? {
        let pixelFormat = Self.textureFormat(for: surface)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: surface.width,
            height: surface.height,
            mipmapped: false)
        descriptor.usage = [.shaderRead]
        guard let created = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
            Self.logger.error("Failed to wrap simulator IOSurface as a Metal texture")
            return nil
        }
        lock.withLock {
            if state.surface === surface {
                while state.textures.count >= limit { state.textures.removeFirst() }
                state.textures.append((surface, created))
            }
        }
        return created
    }
}
