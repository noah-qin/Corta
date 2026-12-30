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
import IOSurface
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

nonisolated struct AndroidSurfaceState: Equatable, Sendable {
    let hasSurface: Bool
    let size: CGSize
    let display: AndroidEmulatorMessages.Display
}

/// Only geometry transitions need the main actor. Coalesce pending frames
/// to one lease and never publish older metadata over a newer surface.
nonisolated final class AndroidSurfaceHandoff: Sendable {
    private struct State {
        var current: AndroidSurfaceState?
        var pending: AndroidSurfaceState?
        var publish: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())

    func submit(_ next: AndroidSurfaceState, publish: @escaping @Sendable () -> Void) -> Bool {
        state.withLock {
            if $0.pending == nil, next == $0.current {
                publish()
                return false
            }
            let schedule = $0.pending == nil
            $0.pending = next
            $0.publish = publish
            return schedule
        }
    }

    func present(_ update: (AndroidSurfaceState) -> Void) {
        while let next = state.withLock({ $0.pending }) {
            update(next)
            let finished = state.withLock {
                guard $0.pending == next else { return false }
                $0.current = next
                $0.publish?()
                $0.publish = nil
                $0.pending = nil
                return true
            }
            if finished { return }
        }
    }
}

extension SimulatorSidebarViewController {
    func retireReplacedAndroidStream(for udid: String) {
        guard let stream = androidScreenStream, stream.udid == udid,
            let serial = AndroidEmulatorManager.cachedSerial(for: udid), stream.serial != serial else { return }
        // A new emulator claimed this AVD while the old connection was
        // still reporting frames. Its old image and pending input must go.
        setKeyboardCapture(false)
        stopLiveStream()
        stopPolling()
        model.previewImage = nil
        model.bundleId = nil
        model.androidDisplay = AndroidEmulatorMessages.Display()
        model.androidGeometry = nil
        model.androidPosture = nil
        model.androidTurnDegrees = 0
        knownOrientations[udid.simulatorKey] = nil
    }

    func startAndroidLiveStream(for udid: String) {
        retireReplacedAndroidStream(for: udid)
        if androidScreenStream?.udid == udid || pendingAndroidStreamUDID == udid { return }
        stopLiveStream(resetOrientation: false)
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        scheduleWaitingPlaceholder()
        pendingAndroidStreamUDID = udid
        let epoch = streamEpoch
        connectionTask = Task { [weak self] in
            let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            guard let self, !Task.isCancelled, self.streamEpoch == epoch, self.pendingAndroidStreamUDID == udid
            else { return }
            self.pendingAndroidStreamUDID = nil
            guard self.canStream else { return }
            guard self.model.device?.udid == udid, self.model.isActiveBooted else { return }
            let hint = self.knownOrientations[udid.simulatorKey] ?? .portrait
            self.setOrientation(hint, animated: false, animateSidebar: true, forceNotify: true)
            guard self.liveDisplayController.isMetalAvailable else {
                self.startPolling()
                self.capturePreviewNow()
                return
            }
            guard let serial else {
                self.fallBackToSnapshots()
                return
            }
            // Opening a live stream must not wait on dumpsys or a second
            // serial lookup. Frame metadata takes precedence over adb.
            self.openAndroidStream(udid: udid, serial: serial)
            self.scheduleGeometry(udid: udid, serial: serial)
            guard let orientation = await AndroidEmulatorManager.currentOrientation(udid: udid),
                !Task.isCancelled, self.streamEpoch == epoch, self.model.device?.udid == udid,
                self.model.androidDisplay.orientation == nil, !self.isRotatingLocally else { return }
            self.knownOrientations[udid.simulatorKey] = orientation
            self.setOrientation(orientation, animated: false, animateSidebar: true)
        }
    }

    private func applyGeometry(_ geometry: AndroidDisplayGeometry, udid: String) {
        model.androidGeometry = geometry
        AndroidEmulatorManager.cacheGeometry(geometry, for: udid)
        var profile = model.chromeProfile
        if let panel = geometry.activePanel, panel != profile.androidPanelSize {
            updateChromeProfile(for: model.device)
            return
        }
        profile.androidCornerRadiiPixels = geometry.corners ?? profile.androidSkin?.corners
        profile.androidCamera = geometry.camera
        if profile != model.chromeProfile { model.chromeProfile = profile }
    }

    // A new aspect can indicate a physical panel switch. No adb polling
    // while the device is idle or while it continues to stream one size.
    private func checkCoverDisplay(udid: String, serial: String, size: CGSize) {
        let panel = model.chromeProfile.androidPanelSize
        guard AndroidEmulatorManager.metadata(for: udid)?.hasCoverDisplay == true,
            panel.height > 0, size.height > 0, abs(size.width / size.height - panel.width / panel.height) > 0.02
        else { return }
        scheduleGeometry(udid: udid, serial: serial, expectedSize: size)
    }

    private func scheduleGeometry(
        udid: String, serial: String, expectedSize: CGSize? = nil, delayed: Bool = false
    ) {
        let epoch = streamEpoch
        geometryTask?.cancel()
        geometryTask = Task { [weak self] in
            for delay in delayed ? [2] : [0, 2] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, self?.streamEpoch == epoch, self?.canStream == true else { return }
                guard let geometry = await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial)
                else { continue }
                guard !Task.isCancelled, let self, self.streamEpoch == epoch, self.model.device?.udid == udid,
                    expectedSize == nil || self.model.liveSurfaceSize == expectedSize else { return }
                self.applyGeometry(geometry, udid: udid)
                return
            }
        }
    }

    private func updateDisplay(_ display: AndroidEmulatorMessages.Display, udid: String, epoch: UUID) {
        guard streamEpoch == epoch, model.device?.udid == udid else { return }
        var display = display
        // PHONE is proto3's zero value and omitted from ImageFormat. A
        // fixed AVD with no mode must still use its own hardware profile.
        if display.mode == nil, AndroidEmulatorManager.metadata(for: udid)?.deviceName == "resizable" {
            display.mode = .phone
        }
        let previous = model.androidDisplay.orientation
        model.androidDisplay = display
        if let orientation = display.orientation {
            if model.hasLiveStream, let previous, previous != orientation {
                let delta = SimulatorPreviewTurn.delta(from: previous, to: orientation)
                withAnimation(.easeInOut(duration: 0.34)) { model.androidTurnDegrees += delta }
            }
            knownOrientations[udid.simulatorKey] = orientation
            guard orientation != model.orientation else { return }
            setOrientation(orientation, animated: false, animateSidebar: true)
        }
    }

    private func updatePosture(_ value: AndroidEmulatorMessages.Posture, serial: String, epoch: UUID) {
        guard streamEpoch == epoch, let udid = model.device?.udid, model.hasAndroidHinge else { return }
        model.androidPosture = value
        scheduleGeometry(udid: udid, serial: serial, delayed: true)
    }

    private func updateAndroidSurface(udid: String, serial: String, size: CGSize, hasSurface: Bool) {
        if hasSurface {
            retryCount = 0
            clearWaitingPlaceholder()
            stopPolling()
            if model.liveSurfaceSize != size {
                model.liveSurfaceSize = size
                checkCoverDisplay(udid: udid, serial: serial, size: size)
            }
            model.lastError = nil
            if !model.hasLiveStream {
                attachIncomingTransitionSnapshotIfNeeded(surfaceSize: size)
            }
        }
        if model.hasLiveStream != hasSurface {
            model.hasLiveStream = hasSurface
        }
    }

    private func openAndroidStream(udid: String, serial: String) {
        liveDisplayController.setPaused(false)
        let renderer = liveDisplayController.renderer
        let session = renderer.beginSession()
        let epoch = streamEpoch
        let handoff = AndroidSurfaceHandoff()
        let stream = AndroidScreenStream(
            udid: udid,
            serial: serial,
            displaySize: AndroidEmulatorManager.primaryPanelSize(for: udid),
            powerSaver: ConfigurationStore.shared.configuration.androidPerformance == .powerSaver,
            modeSizes: AndroidEmulatorManager.metadata(for: udid)?.modeSizes ?? [:],
            posture: { [weak self] posture in
                Task { @MainActor [weak self] in self?.updatePosture(posture, serial: serial, epoch: epoch) }
            },
            onSurfaceUpdate: { [weak self] surface, lease in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                let next = AndroidSurfaceState(hasSurface: hasSurface, size: size, display: lease.display)
                let changed = handoff.submit(next) {
                    renderer.update(surface: surface, lease: lease, session: session)
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.androidScreenStream?.udid == udid else { return }
                    handoff.present { frame in
                        self.updateDisplay(frame.display, udid: udid, epoch: epoch)
                        self.updateAndroidSurface(
                            udid: udid, serial: serial, size: frame.size, hasSurface: frame.hasSurface)
                    }
                }
            },
            onFailure: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.androidScreenStream?.udid == udid else { return }
                    self.fallBackToSnapshots()
                }
            })
        androidScreenStream = stream
        // Estimate the first viewport before SwiftUI has a surface to lay
        // out. The exact fitted pixel size takes over on the first frame.
        let scale = view.window?.backingScaleFactor ?? 1
        let viewport = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        stream.setDisplayPixelSize(androidDisplayPixelSize == .zero ? viewport : androidDisplayPixelSize)
        stream.start()
    }

    /// The displayed shape: an Android tablet's natural orientation is already
    /// landscape, so turning it makes it tall.
    var isAndroidNaturalLandscape: Bool {
        model.isAndroid && model.chromeProfile.androidPanelSize.width > model.chromeProfile.androidPanelSize.height
    }
}
