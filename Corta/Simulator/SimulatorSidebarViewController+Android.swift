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
        guard liveDisplayController.isMetalAvailable else {
            startPolling()
            capturePreviewNow()
            return
        }
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        scheduleWaitingPlaceholder()
        pendingAndroidStreamUDID = udid
        let epoch = streamEpoch
        Task { [weak self] in
            let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            async let orientationTask = AndroidEmulatorManager.currentOrientation(udid: udid)
            async let cornersTask: SimulatorCornerRadii? = serial != nil
                ? AndroidEmulatorManager.displayCornerRadii(for: udid, serial: serial)
                : nil
            let initialOrientation = await orientationTask ?? .portrait
            let displayCorners = await cornersTask
            await MainActor.run {
                guard let self, self.canStream, self.streamEpoch == epoch, self.pendingAndroidStreamUDID == udid else {
                    return
                }
                self.pendingAndroidStreamUDID = nil
                guard self.model.device?.udid == udid, self.model.isActiveBooted else { return }
                if let displayCorners,
                    self.model.chromeProfile.androidCornerRadiiPixels != displayCorners
                {
                    self.model.chromeProfile.androidCornerRadiiPixels = displayCorners
                }
                guard let serial else {
                    self.fallBackToSnapshots()
                    return
                }
                self.knownOrientations[udid.simulatorKey] = initialOrientation
                self.setOrientation(initialOrientation, animated: false, animateSidebar: true, forceNotify: true)
                self.openAndroidStream(udid: udid, serial: serial)
                if displayCorners == nil {
                    self.retryDisplayCorners(udid: udid, serial: serial)
                }
            }
        }
    }

    private func retryDisplayCorners(udid: String, serial: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let retried = await AndroidEmulatorManager.displayCornerRadii(
                for: udid, serial: serial)
            else { return }
            await MainActor.run {
                guard let self,
                    self.model.device?.udid == udid,
                    self.model.chromeProfile.androidCornerRadiiPixels != retried
                else { return }
                self.model.chromeProfile.androidCornerRadiiPixels = retried
            }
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
            displaySize: AndroidEmulatorManager.panelSize(for: udid),
            onSurfaceUpdate: { [weak self] surface, lease in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                renderer.update(surface: surface, lease: lease, session: session)
                let changed = reportState.withLock { state -> Bool in
                    if state.hasSurface == hasSurface && state.size == size {
                        return false
                    }
                    state.hasSurface = hasSurface
                    state.size = size
                    return true
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.androidScreenStream?.udid == udid else { return }
                    if hasSurface {
                        self.retryCount = 0
                        self.clearWaitingPlaceholder()
                        self.stopPolling()
                        if self.model.liveSurfaceSize != size {
                            self.model.liveSurfaceSize = size
                        }
                        self.model.lastError = nil
                        if !self.model.hasLiveStream {
                            self.attachIncomingTransitionSnapshotIfNeeded(surfaceSize: size)
                        }
                    }
                    if self.model.hasLiveStream != hasSurface {
                        self.model.hasLiveStream = hasSurface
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
        if androidDisplayPixelSize != .zero { stream.setDisplayPixelSize(androidDisplayPixelSize) }
        stream.start()
    }

    /// The displayed shape: an Android tablet's natural orientation is already
    /// landscape, so turning it makes it tall.
    var isAndroidNaturalLandscape: Bool {
        model.isAndroid && model.chromeProfile.androidPanelSize.width > model.chromeProfile.androidPanelSize.height
    }
}
