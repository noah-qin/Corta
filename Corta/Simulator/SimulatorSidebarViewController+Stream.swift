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
    func startLiveStream(for udid: String) {
        guard canStream, model.device?.udid.simulatorKey == udid.simulatorKey,
            !model.isPolling else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            startAndroidLiveStream(for: udid)
            return
        }

        let normalized = udid.simulatorKey
        if screenStream?.udid == normalized || pendingIOSStreamUDID == normalized { return }
        stopLiveStream(resetOrientation: false)

        guard liveDisplayController.isMetalAvailable else {
            setOrientation(.portrait, animated: false, animateSidebar: true, forceNotify: true)
            startPolling()
            capturePreviewNow()
            return
        }
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        scheduleWaitingPlaceholder()
        let openingEpoch = streamEpoch
        pendingIOSStreamUDID = normalized
        Task { [weak self] in
            let panel = try? await SimulatorIntegratedPanel.confirmed(udid: normalized)
            guard let self, self.canStream, self.streamEpoch == openingEpoch,
                self.pendingIOSStreamUDID == normalized else { return }
            self.pendingIOSStreamUDID = nil
            guard self.model.device?.udid.simulatorKey == normalized, self.model.isActiveBooted else { return }
            guard let panel else { self.fallBackToSnapshots(); return }
            self.applyDisplay(panel, initial: true)
            self.openIOSLiveStream(udid: normalized, initial: panel)
        }
    }

    private func openIOSLiveStream(udid normalized: String, initial: SimulatorIntegratedPanel) {
        liveDisplayController.setPaused(false)
        let renderer = liveDisplayController.renderer
        let session = renderer.beginSession()
        let epoch = streamEpoch
        let reportState = Mutex<(hasSurface: Bool, size: CGSize)>((false, .zero))
        let stream = SimulatorScreenStream(
            udid: normalized, initial: initial,
            onSurfaceUpdate: { [weak self] surface, _ in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                renderer.update(surface: surface, session: session)
                let changed = reportState.withLock { state -> Bool in
                    if state.hasSurface == hasSurface, state.size == size {
                        return false
                    }
                    state.hasSurface = hasSurface
                    state.size = size
                    return true
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.screenStream?.udid == normalized else { return }
                    self.reportSurface(hasSurface, size: size)
                }
            },
            onFrame: {
                renderer.notifyFrame()
            },
            onOrientationChange: { [weak self] panel in
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.screenStream?.udid == normalized,
                        self.screenStream?.selected == panel else { return }
                    self.applyDisplay(panel)
                }
            },
            onFailure: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.screenStream?.udid == normalized else { return }
                    self.fallBackToSnapshots()
                }
            })
        screenStream = stream
        stream.start()
        scheduleFirstFrameCheck(udid: normalized, epoch: epoch)
    }

    private func reportSurface(_ hasSurface: Bool, size: CGSize) {
        if hasSurface {
            retryCount = 0
            clearWaitingPlaceholder()
            stopPolling()
            if model.liveSurfaceSize != size {
                model.liveSurfaceSize = size
            }
            model.lastError = nil
            if !model.hasLiveStream {
                attachIncomingTransitionSnapshotIfNeeded(surfaceSize: size)
            }
        } else {
            scheduleExternalSyncRefresh()
            // DeviceKit owns two independent views. A transient disconnect
            // of the outgoing raw surface must not recreate the 3D model.
            if model.usesNativeDuo, model.hasLiveStream, model.isActiveBooted { return }
        }
        if model.hasLiveStream != hasSurface {
            model.hasLiveStream = hasSurface
        }
    }

    func applyDisplay(_ panel: SimulatorIntegratedPanel, initial: Bool = false) {
        model.activeIOSPanel = panel
        // Physical pose is separate from the active panel's framebuffer axes.
        // Only the raw, non-DeviceKit preview needs a transform from these axes.
        let native = model.usesNativeDuo
        guard let visible = panel.previewOrientation(nativeDuo: native) else {
            if native && reportedLandscape {
                reportedLandscape = false
                onOrientationChanged?(false, false)
            }
            return
        }
        if initial || model.orientation != visible {
            setOrientation(visible, animated: false, animateSidebar: !native, forceNotify: initial)
        }
    }

    private func scheduleFirstFrameCheck(udid normalized: String, epoch: UUID) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.streamEpoch == epoch,
                self.screenStream?.udid == normalized,
                !self.model.hasLiveStream,
                self.model.isActiveBooted
            else { return }
            if self.refreshTimer == nil {
                self.startPolling()
            }
            self.capturePreviewNow()
        }
    }

    /// Hidden, covered, or closed panels stop pulling simulator frames.
    /// The last presented drawable stays on the Metal layer.
    func windowOcclusionChanged(_ changed: ObjectIdentifier?) {
        guard isPanelOpen, let window = view.window, changed == ObjectIdentifier(window) else { return }
        if window.occlusionState.contains(.visible) {
            liveDisplayController.setPaused(false)
            if model.isActiveBooted, let udid = model.device?.udid,
                screenStream == nil, androidScreenStream == nil, refreshTimer == nil
            {
                startLiveStream(for: udid)
            }
        } else {
            liveDisplayController.setPaused(true)
            stopLiveStream(resetOrientation: false)
            clearTransitionOverlay()
            setKeyboardCapture(false)
            stopPolling()
        }
    }

    func applyPreviewOrientation(from image: NSImage) {
        guard !model.hasLiveStream, !isRotatingLocally else { return }
        let size = image.size
        guard size.width > 1, size.height > 1 else { return }
        if (size.width > size.height) != isAndroidNaturalLandscape {
            if !model.orientation.isLandscape {
                setOrientation(.landscapeRight, animated: true)
            }
        } else if model.orientation.isLandscape {
            setOrientation(.portrait, animated: true)
        }
    }
}
