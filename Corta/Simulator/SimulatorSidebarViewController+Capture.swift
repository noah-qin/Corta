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
        guard let target = model.actionTarget else { return }
        let udid = target.udid
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        Task { [weak self] in
            do {
                let path = isAndroid
                    ? try await AndroidEmulatorManager.captureScreenshotToDesktop(udid: udid)
                    : try await SimctlManager.captureScreenshotToDesktop(udid: udid)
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
        guard let udid = model.device?.udid, model.isActiveBooted, recordingTask == nil,
            !model.isChangingHinge || model.isRecording else { return }
        let owner = recordingOwner
        recordingTask = Task { [weak self] in
            let recordings = SimulatorRecordings.shared
            defer { if !Task.isCancelled { self?.recordingTask = nil } }
            do {
                let state = recordings.state(udid, owner: owner)
                if state == "recording" || state == "failed" {
                    _ = try await recordings.finish(udid, owner: owner, retry: state == "failed")
                    return
                }
                try await recordings.start(udid, owner: owner, out: nil) { [weak self] result in
                    guard let self, self.model.device?.udid == udid else { return }
                    self.model.isRecording = false
                    switch result {
                    case .success:
                        if self.model.actionIssue?.context == .record { self.model.hidError = nil }
                        self.showToast(L10n.text("simulator.sidebar.recordingSaved"))
                    case .failure(let error):
                        self.model.showIssue(SimulatorIssue(error, context: .record))
                    }
                }
                guard !Task.isCancelled, self?.model.device?.udid == udid else {
                    recordings.stopAll(pane: owner)
                    return
                }
                self?.model.isRecording = true
                self?.model.hidError = nil
            } catch {
                guard !Task.isCancelled else { return }
                self?.model.showIssue(SimulatorIssue(error, context: .record))
            }
        }
    }

    func stopActiveRecordingIfNeeded() {
        recordingTask?.cancel()
        recordingTask = nil
        model.isRecording = false
        SimulatorRecordings.shared.stopAll(pane: recordingOwner)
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
        let route = model.hasLiveStream ? screenStream?.confirmedPanel : model.activeIOSPanel
        guard let panel = route, !model.isChangingHinge, !isRotatingLocally,
            panel.id == model.activeIOSPanel?.id else {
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
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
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
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        AndroidEmulatorManager.press(udid: udid, key, action: action)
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
