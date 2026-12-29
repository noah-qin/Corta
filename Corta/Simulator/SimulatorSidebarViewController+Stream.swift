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

/// One stream publishes changes from its display queue. The main actor
/// can fall behind, including a gap followed by a surface of the same size.
nonisolated final class SimulatorSurfaceReports: Sendable {
    private struct State {
        var hasSurface = false
        var size = CGSize.zero
        var revision: UInt64 = 0
    }

    private let state = Mutex(State())

    func update(hasSurface: Bool, size: CGSize) -> UInt64? {
        state.withLock {
            guard $0.hasSurface != hasSurface || $0.size != size else { return nil }
            $0.hasSurface = hasSurface
            $0.size = size
            $0.revision &+= 1
            return $0.revision
        }
    }

    func isCurrent(_ revision: UInt64) -> Bool {
        state.withLock { $0.revision == revision }
    }
}

extension SimulatorSidebarViewController {
    func startLiveStream(for udid: String) {
        guard canStream, model.device?.udid.simulatorKey == udid.simulatorKey,
            !model.isPolling else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            startAndroidLiveStream(for: udid)
            return
        }

        if SimulatorLifecycleTracker.shared.consumeMigrationWarning(udid) {
            showToast(L10n.text("simulator.sidebar.migrationWarning"))
        }
        let normalized = udid.simulatorKey
        let native = model.wantsNativeDisplay
        if native ? model.nativeDisplayID == udid && screenStream == nil : screenStream?.udid == normalized { return }
        prepareIOSPipeline(for: udid)
        let previous = model.activeIOSPanel
        if native {
            model.nativeDisplayID = udid
            clearTransitionOverlay()
            clearWaitingPlaceholder()
            if let previous { applyDisplay(previous, initial: true) }
            refreshNativePanel()
            return
        }
        // DeviceKit owns input for native previews. The simulator starts
        // HID sessions serially. Warming unused raw touch/button channels
        // ahead of the hinge can block its first command for seconds.
        SimulatorHIDBridge.shared.warmUp(udid: udid)
        guard liveDisplayController.isMetalAvailable else {
            model.nativeDisplayID = nil
            startPolling()
            capturePreviewNow()
            return
        }
        scheduleWaitingPlaceholder()
        // A cached ID can warm the subscription. The stream waits for
        // public confirmation before forwarding even the first image.
        let hint = previous ?? SimulatorHIDBridge.shared.resolveTouchPanel(for: normalized)
        openIOSLiveStream(udid: normalized, initial: hint)
    }

    func prepareIOSPipeline(for udid: String) {
        let previous = model.activeIOSPanel
        // Native -> screen -> native can finish before the new stream delivers
        // a surface. Keep the original view identity through both transitions.
        let keepNative = model.isActiveBooted && model.device?.udid == udid && model.nativeDisplayID == udid
            && previous?.integratedIDs.count == 1 && !model.isAndroid
        if keepNative { model.previewImage = nil }
        stopLiveStream(resetOrientation: false, keepNativeDisplay: keepNative)
        model.activeIOSPanel = previous
    }

    func synchronizePipeline() {
        guard let id = model.device?.udid, !model.isAndroid, model.isActiveBooted, canStream else { return }
        if model.wantsNativeDisplay != (model.nativeDisplayID != nil && screenStream == nil) {
            stopPolling()
            startLiveStream(for: id)
        } else if let panel = model.activeIOSPanel {
            applyDisplay(panel, initial: true)
        }
    }

    func refreshNativePanel(afterMotion: Bool = false) {
        guard let id = model.nativeDisplayID, canStream else { return }
        panelTask?.cancel()
        let epoch = streamEpoch
        panelTask = Task { [weak self] in
            // The guest can still be switching screens at the mechanical
            // stop. Let the native animation finish before querying the
            // route and coalesce a quick reversal into the latest stop.
            if afterMotion {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, self?.model.nativePose != .partial else { return }
            }
            guard let panel = try? await SimulatorIntegratedPanel.confirmed(udid: id), !Task.isCancelled,
                let self, self.streamEpoch == epoch, self.model.nativeDisplayID == id else { return }
            self.applyDisplay(panel, initial: true)
        }
    }

    private func openIOSLiveStream(udid normalized: String, initial: SimulatorIntegratedPanel?) {
        liveDisplayController.setPaused(false)
        let renderer = liveDisplayController.renderer
        let session = renderer.beginSession()
        let epoch = streamEpoch
        let reports = SimulatorSurfaceReports()
        let stream = SimulatorScreenStream(
            udid: normalized, initial: initial,
            onSurfaceUpdate: { [weak self] surface, source in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                let panelID = source.integratedIDs.count == 2 ? source.id : nil
                renderer.update(surface: surface, session: session, panelID: panelID)
                guard let revision = reports.update(hasSurface: hasSurface, size: size) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.streamEpoch == epoch, self.screenStream?.udid == normalized,
                        reports.isCurrent(revision) else { return }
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
                    if self.model.wantsNativeDisplay { self.synchronizePipeline() }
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
        scheduleFirstFrameCheck(udid: normalized, epoch: epoch, recovering: model.hasLiveStream)
    }

    func reportSurface(_ hasSurface: Bool, size: CGSize) {
        if hasSurface {
            firstFrameTask?.cancel()
            if model.isLeavingNativeDisplay { model.nativeDisplayID = nil }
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
            if model.hasLiveStream, model.isActiveBooted {
                inputSession.cancel()
                inputSession = SimulatorInputSession()
                if !model.usesNativeDuo, let id = screenStream?.udid {
                    scheduleFirstFrameCheck(udid: id, epoch: streamEpoch, recovering: true)
                }
                // Only Duo keeps the old drawable mounted during a panel change.
                // The renderer has dropped the source and revoked touch readiness.
                if model.isDualScreenIOS { return }
            }
        }
        if model.hasLiveStream != hasSurface {
            model.hasLiveStream = hasSurface
        }
    }

    func applyDisplay(_ panel: SimulatorIntegratedPanel, initial: Bool = false) {
        let hadPanel = model.activeIOSPanel != nil
        if model.activeIOSPanel != panel {
            inputSession.cancel()
            inputSession = SimulatorInputSession()
        }
        model.activeIOSPanel = panel
        // Old properties callbacks can arrive between a click and the
        // acknowledgement. Keep the verified route, not its stale angle.
        guard !isRotatingLocally else { return }
        let native = model.usesNativeDuo
        let liveSingle = (screenStream != nil || model.nativeDisplayID != nil) && panel.integratedIDs.count == 1
        guard let visible = panel.previewOrientation(nativeDuo: native, liveSingleScreen: liveSingle) else {
            if native && reportedLandscape {
                reportedLandscape = false
                onOrientationChanged?(false, false)
            }
            return
        }
        if initial || model.orientation != visible {
            let animate = liveSingle && hadPanel && !initial && model.hasLiveStream
            setOrientation(visible, animated: animate, animateSidebar: !native, forceNotify: initial)
        }
    }

    private func scheduleFirstFrameCheck(udid normalized: String, epoch: UUID, recovering: Bool) {
        firstFrameTask?.cancel()
        firstFrameTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self?.canStream == true else { return }
            guard let self, self.streamEpoch == epoch,
                self.screenStream?.udid == normalized,
                self.model.isActiveBooted
            else { return }
            if recovering {
                self.fallBackToSnapshots()
                return
            }
            self.finishWaitingForSurface()
        }
    }

    func finishWaitingForSurface() {
        guard !model.hasLiveStream else { return }
        // Snapshot polling requires an unmounted native view. Keep the
        // subscription alive so a late confirmed surface can still take over.
        if model.isLeavingNativeDisplay { model.nativeDisplayID = nil }
        if refreshTimer == nil { startPolling() }
        capturePreviewNow()
    }

    func resumeIOSStream() {
        guard let stream = screenStream else { return }
        stream.setPaused(false)
        // The previous timeout may have expired while the window was hidden.
        // A second nil surface is coalesced, so it cannot restart recovery.
        if !liveDisplayController.renderer.hasSurface {
            scheduleFirstFrameCheck(udid: stream.udid, epoch: streamEpoch, recovering: model.hasLiveStream)
        }
    }

    func windowOcclusionChanged(_ changed: ObjectIdentifier?) {
        guard isPanelOpen, let window = view.window, changed == ObjectIdentifier(window) else { return }
        changeVisibility(visible: window.occlusionState.contains(.visible) && !window.isMiniaturized)
    }

    func changeVisibility(visible: Bool, immediately: Bool = false) {
        guard isPanelOpen else { return }
        if visible {
            suspensionTask?.cancel()
            softPaused = false
            liveDisplayController.setPaused(false)
            androidScreenStream?.setPaused(false)
            if isSuspended {
                isSuspended = false
                refreshDevices(autoAttachBooted: false)
                if let id = model.device?.udid, model.isActiveBooted, !model.isAndroid,
                    !model.wantsNativeDisplay, model.nativeDisplayID == nil, liveDisplayController.isMetalAvailable {
                    openIOSLiveStream(udid: id.simulatorKey, initial: model.activeIOSPanel)
                }
            }
            resumeIOSStream()
            if model.isActiveBooted, let udid = model.device?.udid,
                screenStream == nil, androidScreenStream == nil, model.nativeDisplayID == nil {
                startLiveStream(for: udid)
            } else if model.isActiveBooted, !model.isAndroid,
                model.nativeDisplayID != nil || model.wantsNativeDisplay {
                synchronizePipeline()
            }
        } else {
            guard !softPaused || immediately else { return }
            softPaused = true
            liveDisplayController.setPaused(true)
            screenStream?.setPaused(true)
            androidScreenStream?.setPaused(true)
            clearTransitionOverlay()
            setKeyboardCapture(false)
            stopPolling()
            suspensionTask?.cancel()
            let delay = model.isAndroid ? 8 : 30
            suspensionTask = Task { [weak self] in
                if !immediately { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, self?.softPaused == true else { return }
                self?.suspendSources()
                // Keep the native view alive through ordinary Space changes.
                try? await Task.sleep(for: .seconds(300 - delay))
                if !Task.isCancelled, self?.softPaused == true { self?.model.nativeDisplayID = nil }
            }
        }
    }

    func suspendSources() {
        isSuspended = true
        panelTask?.cancel()
        geometryTask?.cancel()
        firstFrameTask?.cancel()
        if let stream = screenStream {
            streamEpoch = UUID()
            rotationTask?.cancel()
            isRotatingLocally = false
            inputSession.cancel()
            inputSession = SimulatorInputSession()
            stream.stop()
            screenStream = nil
            // Keep the last drawable mounted, but retire its subscription.
            // A late update must not make the previous source look current
            // when the next subscription checks for a missing first frame.
            liveDisplayController.renderer.beginSession()
            liveDisplayController.update(surface: nil)
        }
        androidScreenStream?.suspendFrames()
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
