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

extension SimulatorSidebarViewController {
    func startAndroidLiveStream(for udid: String) {
        if androidScreenStream?.udid == udid || pendingAndroidStreamUDID == udid { return }
        stopLiveStream(resetOrientation: false)
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        scheduleWaitingPlaceholder()
        pendingAndroidStreamUDID = udid
        let epoch = streamEpoch
        Task { [weak self] in
            let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            async let orientationTask = AndroidEmulatorManager.currentOrientation(udid: udid)
            async let geometry = Self.readGeometry(for: udid, serial: serial)
            let initialOrientation = await orientationTask ?? .portrait
            let display = await geometry
            guard let self, self.canStream, self.streamEpoch == epoch, self.pendingAndroidStreamUDID == udid
            else { return }
            self.pendingAndroidStreamUDID = nil
            guard self.model.device?.udid == udid, self.model.isActiveBooted else { return }
            self.knownOrientations[udid.simulatorKey] = initialOrientation
            self.setOrientation(initialOrientation, animated: false, animateSidebar: true, forceNotify: true)
            if let display { self.applyGeometry(display, udid: udid) }
            if let serial, display == nil { self.retryDisplayGeometry(udid: udid, serial: serial) }
            guard self.liveDisplayController.isMetalAvailable else {
                self.startPolling()
                self.capturePreviewNow()
                return
            }
            guard let serial else {
                self.fallBackToSnapshots()
                return
            }
            self.openAndroidStream(udid: udid, serial: serial)
        }
    }

    private static func readGeometry(for udid: String, serial: String?) async -> AndroidDisplayGeometry? {
        guard let serial else { return nil }
        return await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial)
    }

    private func applyGeometry(_ geometry: AndroidDisplayGeometry, udid: String) {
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
        let epoch = streamEpoch
        Task { [weak self] in
            guard let geometry = await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial),
                let self, self.streamEpoch == epoch, self.model.liveSurfaceSize == size,
                self.model.device?.udid == udid else { return }
            self.applyGeometry(geometry, udid: udid)
        }
    }

    private func retryDisplayGeometry(udid: String, serial: String) {
        let epoch = streamEpoch
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard self?.streamEpoch == epoch, self?.canStream == true,
                let retried = await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial),
                let self, self.streamEpoch == epoch, self.model.device?.udid == udid
            else { return }
            self.applyGeometry(retried, udid: udid)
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
        model.androidDisplay = display
        if let orientation = display.orientation, orientation != model.orientation {
            setOrientation(orientation, animated: false, animateSidebar: true)
        }
    }

    private func updatePosture(_ value: AndroidEmulatorMessages.Posture, serial: String, epoch: UUID) {
        guard streamEpoch == epoch, let udid = model.device?.udid, model.hasAndroidHinge else { return }
        model.androidPosture = value
        retryDisplayGeometry(udid: udid, serial: serial)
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
        let reportState = Mutex<(hasSurface: Bool, size: CGSize)>((false, .zero))
        let stream = AndroidScreenStream(
            udid: udid,
            serial: serial,
            displaySize: AndroidEmulatorManager.primaryPanelSize(for: udid),
            powerSaver: ConfigurationStore.shared.configuration.androidPerformance == .powerSaver,
            modeSizes: AndroidEmulatorManager.metadata(for: udid)?.modeSizes ?? [:],
            metadata: { [weak self] display in
                Task { @MainActor [weak self] in self?.updateDisplay(display, udid: udid, epoch: epoch) }
            },
            posture: { [weak self] posture in
                Task { @MainActor [weak self] in self?.updatePosture(posture, serial: serial, epoch: epoch) }
            },
            onSurfaceUpdate: { [weak self] surface, lease in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                renderer.update(surface: surface, lease: lease, session: session)
                let changed = reportState.withLock { state -> Bool in
                    if state.hasSurface == hasSurface && state.size == size { return false }
                    state = (hasSurface, size)
                    return true
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.androidScreenStream?.udid == udid else { return }
                    self.updateAndroidSurface(udid: udid, serial: serial, size: size, hasSurface: hasSurface)
                }
            },
            onFailure: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.androidScreenStream?.udid == udid else { return }
                    self.fallBackToSnapshots()
                }
            })
        androidScreenStream = stream
        if androidDisplayPixelSize != .zero { stream.setDisplayPixelSize(androidDisplayPixelSize) }
        stream.start()
    }

    /// The displayed shape: an Android tablet's natural orientation is already
    /// landscape, so turning it makes it tall.
    var isAndroidNaturalLandscape: Bool {
        model.isAndroid && model.chromeProfile.androidPanelSize.width > model.chromeProfile.androidPanelSize.height
    }
}
