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
        var panelID: UInt32?
        var paused = false
        var layer: CAMetalLayer?
        var layerRevision: UInt64 = 0
    }

    private static let tracePresentation = DiagnosticsEnvironment.simulatorMetrics()
    private static let snapshotCIContext = CIContext(
        options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let scaler: SimulatorFrameScaler?
    private let renderQueue = DispatchQueue(label: "dev.noahqin.Corta.sim-metal", qos: .userInteractive)
    private let lock = NSLock()
    private var state = RenderState()

    var isAvailable: Bool {
        device != nil && commandQueue != nil && scaler != nil
    }

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        self.scaler = device.flatMap { SimulatorFrameScaler(device: $0) }
    }

    /// iOS simulator surfaces are BGRA. Android frames stay RGBA so the
    /// screenshot buffer can be copied without a channel swap.
    static func textureFormat(for surface: IOSurface) -> MTLPixelFormat {
        surface.pixelFormat == kCVPixelFormatType_32RGBA ? .rgba8Unorm : .bgra8Unorm
    }

    var hasSurface: Bool { lock.withLock { state.surface != nil } }

    var hasPresented: Bool { lock.withLock { state.presented } }

    var presentedPanelID: UInt32? {
        lock.withLock { state.presented ? state.panelID : nil }
    }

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

    func updateDrawableSize(_ size: CGSize, force: Bool = false) {
        let shouldRender = lock.withLock { () -> Bool in
            let rounded = CGSize(width: max(0, size.width.rounded()), height: max(0, size.height.rounded()))
            guard force || state.drawableSize != rounded else { return false }
            state.drawableSize = rounded
            return !state.paused && state.surface != nil && rounded.width >= 1 && rounded.height >= 1
        }
        if shouldRender { scheduleRender(force: true) }
    }

    @discardableResult
    func beginSession() -> UUID {
        lock.withLock {
            state.session = UUID()
            state.panelID = nil
            state.presentationRetries = 0
            state.presented = false
            return state.session
        }
    }

    func update(
        surface: IOSurface?, lease: AndroidFrameLease? = nil, session: UUID? = nil, panelID: UInt32? = nil
    ) {
        let shouldRender = lock.withLock { () -> Bool in
            if let session, state.session != session { return false }
            let source = surface == nil ? nil : panelID
            if state.panelID != source {
                // A late presentation from the outgoing panel cannot unlock its replacement.
                state.panelID = source
                state.layerRevision &+= 1
                state.presented = false
                state.presentationRetries = 0
            }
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
        let revision: UInt64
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
                                 lease: state.lease, session: state.session, revision: state.layerRevision)
            }
            guard let snapshot else { return }
            renderOneFrame(snapshot)
        }
    }

    private func renderOneFrame(_ snapshot: PendingRender) {
        let surface = snapshot.surface
        let layer = snapshot.layer
        let lease = snapshot.lease
        let session = snapshot.session
        guard let device, let commandQueue, let scaler else { return }

        guard let texture = snapshot.texture ?? wrap(surface, device: device, limit: lease == nil ? 4 : 3) else {
            return
        }

        // Capture the seed before encoding so a concurrent update arriving
        // mid-frame is not swallowed as already rendered.
        let seed = IOSurfaceGetSeed(surface)

        guard let drawable = layer.nextDrawable() else {
            retryDrawable(for: surface)
            return
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
            lock.withLock({ state.session == session && state.layer === layer && !state.paused }) else { return }

        guard scaler.encode(texture, into: drawable.texture, buffer: commandBuffer, isAndroid: lease != nil)
        else { return }

        guard let ticket = lock.withLock({ () -> (UInt64, Bool)? in
            guard state.session == session, state.layer === layer, state.layerRevision == snapshot.revision,
                !state.paused else { return nil }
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

    private func retryDrawable(for surface: IOSurface) {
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
