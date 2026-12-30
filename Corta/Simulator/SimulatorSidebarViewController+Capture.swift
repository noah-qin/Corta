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
    func capturePreviewNow() {
        guard canStream, let active = model.device,
            active.state == "Booted",
            !model.isBooting,
            !model.isPresenting,
            !isCapturing,
            view.window?.occlusionState.contains(.visible) != false
        else { return }
        isCapturing = true
        let udid = active.udid
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        captureTask = Task { [weak self] in
            do {
                let (image, selection): (NSImage?, SimulatorIntegratedPanel?) = if isAndroid {
                    (try await AndroidEmulatorManager.capturePreviewImage(udid: udid), nil)
                } else {
                    try await SimctlManager.panelPreview(udid: udid)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.isCapturing = false
                    if let image, self.canStream, self.model.device?.udid == udid, !self.model.isPresenting {
                        if isAndroid, let panel = AndroidEmulatorManager.cachedGeometry(for: udid)?.activePanel,
                            self.model.chromeProfile.androidPanelSize != panel
                        {
                            self.updateChromeProfile(for: active)
                        }
                        self.model.previewImage = image
                        self.model.lastError = nil
                        if isAndroid { self.applyPreviewOrientation(from: image) }
                        self.applyPreviewSelection(selection)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.isCapturing = false
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func applyPreviewSelection(_ panel: SimulatorIntegratedPanel?) {
        guard let panel, !model.isChangingHinge, !isRotatingLocally else { return }
        applyDisplay(panel)
    }

    func captureScreenshotToDesktop() {
        let controls = model.deviceControls
        guard controls.allows(.input), let target = controls.target else { return }
        let udid = target.udid
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        let output = SimulatorTempStorage.desktopCapture(
            deviceName: model.device?.name, android: isAndroid, video: false).path
        Task { [weak self] in
            guard let current = self?.model.deviceControls, controls.accepts(.input, current: current) else { return }
            do {
                let path = isAndroid
                    ? try await AndroidEmulatorManager.captureScreenshot(udid: udid, outputPath: output).path
                    : try await SimctlManager.captureScreenshot(udid: udid, outputPath: output).path
                await MainActor.run {
                    guard self?.model.actionTarget == target, self?.isPanelOpen == true else { return }
                    if self?.model.isPresenting == false {
                        self?.updatePreview(from: path)
                    }
                    self?.showToast(L10n.text("simulator.sidebar.savedToDesktop"))
                }
            } catch {
                await MainActor.run {
                    guard self?.model.actionTarget == target else { return }
                    self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func toggleRecording() {
        guard recordingTask == nil, let target = model.recordingTarget else { return }
        model.recordingOwner = recordingOwner
        let action = model.recordingAction
        guard action.isEnabled else { return }
        model.recordingRequest = action
        recordingTask = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.model.recordingRequest = nil
                    self?.recordingTask = nil
                }
            }
            guard !Task.isCancelled, let self, model.recordingTarget == target,
                model.availableRecordingAction == action else { return }
            if action == .start {
                await startRecording(target)
                return
            }
            do {
                _ = try await model.recordings.finish(
                    target.udid, owner: recordingOwner, retry: action == .retry, out: nil)
                guard !Task.isCancelled, model.recordingTarget == target else { return }
                recordingSaved()
            } catch {
                guard !Task.isCancelled, model.recordingTarget == target else { return }
                model.showIssue(SimulatorIssue(error, context: .record))
            }
        }
    }

    private func startRecording(_ target: SimulatorActionTarget) async {
        let id = target.udid
        let session = UUID()
        model.recordingSessions[id] = session
        do {
            let output = SimulatorTempStorage.desktopCapture(
                deviceName: model.device?.name, android: target.isAndroid, video: true)
            try await model.recordings.start(id, owner: recordingOwner, out: output.path) { [weak self] result in
                // The original completion runs again on every retry, even after
                // closing and reselecting. Keep recovery scoped to that session.
                guard let self, model.recordingSessions[id] == session else { return }
                let issue: SimulatorIssue?
                switch result {
                case .success:
                    model.recordingSessions[id] = nil
                    issue = nil
                case .failure(let error):
                    issue = SimulatorIssue(error, context: .record)
                }
                model.recordingRecovery[id] = issue
                model.recordingRevision &+= 1
                guard model.device?.udid == id else { return }
                model.isRecording = false
                // Explicit finishes report to the caller that requested them.
                guard model.recordingTarget == target, model.recordingRequest == nil else { return }
                if let issue { model.showIssue(issue) } else { recordingSaved() }
            }
            guard !Task.isCancelled, model.recordingTarget == target else { return }
            model.isRecording = model.recordings.state(id, owner: recordingOwner) == "recording"
            model.hidError = nil
        } catch {
            guard !Task.isCancelled, model.recordingTarget == target else { return }
            model.recordingSessions[id] = nil
            model.showIssue(SimulatorIssue(error, context: .record))
        }
    }

    private func recordingSaved() {
        if model.actionIssue?.context == .record { model.hidError = nil }
        showToast(L10n.text("simulator.sidebar.recordingSaved"))
    }

    func stopActiveRecordingIfNeeded() {
        recordingTask?.cancel()
        recordingTask = nil
        model.recordingRequest = nil
        model.isRecording = false
        model.recordings.stopAll(pane: recordingOwner, includeSidebar: false)
    }

    func touchPanel(confirmed: SimulatorIntegratedPanel?, presentedID: UInt32?) -> SimulatorIntegratedPanel? {
        guard model.nativeDisplayID == nil, !model.isChangingHinge, !isRotatingLocally,
            let active = model.activeIOSPanel else { return nil }
        guard model.hasLiveStream else {
            if screenStream != nil && !model.isPolling { return nil }
            if active.integratedIDs.count == 2, !model.isPolling || model.previewImage == nil { return nil }
            return active
        }
        guard let confirmed, confirmed.id == active.id else { return nil }
        if confirmed.integratedIDs.count == 2, presentedID != confirmed.id { return nil }
        return confirmed
    }

    func handleTouch(normalizedPoint: CGPoint, phase: SimulatorHIDBridge.TouchPhase) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            AndroidEmulatorManager.enqueueTouch(
                udid: udid,
                normalizedPoint: normalizedPoint,
                phase: phase, display: model.androidDisplay)
            if !model.isPresenting, phase == .ended {
                refreshPreviewSoon()
            }
            return
        }
        let session = inputSession
        guard let panel = touchPanel(confirmed: screenStream?.confirmedPanel,
                                     presentedID: liveDisplayController.renderer.presentedPanelID) else {
            session.queue.async { session.lift() }
            if phase == .began { showToast(L10n.text("simulator.sidebar.waiting")) }
            return
        }
        SimulatorHIDBridge.shared.enqueueTouch(
            session: session, panel: panel, udid: udid,
            normalizedPoint: panel.digitizerPoint(normalizedPoint, surfaceLocal: model.hasLiveStream),
            phase: phase,
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard self?.inputSession === session else { return }
                    self?.model.hidError = message
                }
            },
            onSuccess: { [weak self] in
                Task { @MainActor [weak self] in
                    if self?.inputSession === session, self?.model.hidError != nil {
                        self?.model.hidError = nil
                    }
                }
            })
        if !model.isPresenting { refreshAfterTouch(phase) }
    }

    private func refreshAfterTouch(_ phase: SimulatorHIDBridge.TouchPhase) {
        switch phase {
        case .began:
            lastDragRefresh = .now
        case .moved:
            let now = ContinuousClock.now
            if now - lastDragRefresh >= .milliseconds(220) {
                lastDragRefresh = now
                capturePreviewNow()
            }
        case .ended:
            for delayMs in [150, 450, 900] {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    self?.capturePreviewNow()
                }
            }
        }
    }

    func pressHardwareButton(_ button: SimulatorHIDBridge.HardwareButton) {
        let controls = model.deviceControls
        guard controls.allows(.input), let target = controls.target else { return }
        let udid = target.udid
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            let key: AndroidEmulatorManager.HardwareKey = switch button {
            case .home: .home
            case .lock: .power
            case .volumeUp: .volumeUp
            case .volumeDown: .volumeDown
            }
            pressAndroidKey(key)
            return
        }
        SimulatorHIDBridge.shared.pressButton(udid: udid, button: button) { [weak self] message in
            Task { @MainActor [weak self] in
                guard self?.model.actionTarget == target else { return }
                self?.model.hidError = message
            }
        }
        if !model.isPresenting {
            refreshPreviewSoon()
        }
    }

    func pressHIDButton(usagePage: UInt32, usage: UInt32) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        SimulatorHIDBridge.shared.pressHIDUsage(
            udid: udid,
            usagePage: usagePage,
            usage: usage
        ) { [weak self] message in
            Task { @MainActor [weak self] in
                self?.model.hidError = message
            }
        }
        if !model.isPresenting {
            refreshPreviewSoon()
        }
    }

    func pressAndroidKey(
        _ key: AndroidEmulatorManager.HardwareKey,
        action: AndroidEmulatorMessages.KeyAction = .press
    ) {
        let controls = model.deviceControls
        guard let target = controls.target, target.isAndroid,
            action == .up || controls.allows(.input) else { return }
        AndroidEmulatorManager.press(udid: target.udid, key, action: action)
        if action != .down { refreshPreviewSoon() }
    }

    func setHIDButton(usagePage: UInt32, usage: UInt32, down: Bool) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            if down {
                pressHIDButton(usagePage: usagePage, usage: usage)
            }
            return
        }
        let session = inputSession
        SimulatorHIDBridge.shared.setHIDUsage(
            udid: udid,
            usagePage: usagePage,
            usage: usage,
            down: down,
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard self?.inputSession === session else { return }
                    self?.model.hidError = message
                }
            },
            onSuccess: { [weak self] in
                Task { @MainActor [weak self] in
                    if self?.inputSession === session, self?.model.hidError != nil {
                        self?.model.hidError = nil
                    }
                }
            }
        )
        if !down, !model.isPresenting {
            refreshPreviewSoon()
        }
    }
}
