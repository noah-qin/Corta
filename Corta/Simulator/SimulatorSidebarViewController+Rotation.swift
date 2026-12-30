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
import os
import QuartzCore
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension SimulatorSidebarViewController {
    func syncPhysicalOrientation(_ orientation: SimctlManager.PhysicalOrientation, udid: String) async {
        guard model.device?.udid == udid else { return }
        if model.isAndroid {
            if !model.hasLiveStream { syncOrientation(orientation) }
            return
        }
        if !isRotatingLocally, model.hasLiveStream, model.activeIOSPanel?.integratedIDs.count == 1 {
            setOrientation(orientation, animated: true)
        }
        screenStream?.refreshPanel(immediate: true)
        if model.nativeDisplayID != nil { refreshNativePanel() }
        if !model.isPresenting { refreshPreviewSoon() }
    }

    func syncOrientation(_ orientation: SimctlManager.PhysicalOrientation) {
        guard isPanelOpen, let id = model.device?.udid else { return }
        knownOrientations[id.simulatorKey] = orientation
        setOrientation(orientation, animated: true, animateSidebar: true)
    }

    func rotateDevice(_ direction: SimctlManager.RotationDirection) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        let previous = model.orientation
        let predicted = previous.rotated(direction)
        let delta: Double = direction == .right ? 90 : -90
        if !isAndroid {
            if model.isPresenting, model.activeIOSPanel?.integratedIDs.count == 1,
                model.activeIOSPanel?.chassisOrientation != nil {
                rotateSingleScreen(udid: udid, target: predicted, delta: delta)
            } else {
                rotateIOS(udid, direction)
            }
            return
        }
        rotateAndroid(udid, direction)
    }

    private func rotateAndroid(_ udid: String, _ direction: SimctlManager.RotationDirection) {
        let previous = model.orientation
        let predicted = previous.rotated(direction)
        let delta: Double = direction == .right ? 90 : -90
        rotationGeneration &+= 1
        let generation = rotationGeneration
        isRotatingLocally = true
        // Android supplies already-rotated pixels. Wait for their matching
        // display metadata before resizing the sidebar or changing the shell.
        if !model.hasLiveStream { setOrientation(predicted, animated: true, preferredDelta: delta) }
        Task { [weak self] in
            do {
                let actual = try await AndroidEmulatorManager.rotate(udid: udid, direction: direction)
                await MainActor.run {
                    guard let self, self.rotationGeneration == generation,
                        self.model.device?.udid == udid else { return }
                    self.isRotatingLocally = false
                    self.model.hidError = nil
                    guard !self.model.hasLiveStream else { return }
                    self.knownOrientations[udid.simulatorKey] = actual
                    if actual != predicted {
                        self.setOrientation(actual, animated: true)
                    }
                    if !self.model.isPresenting {
                        self.refreshPreviewSoon()
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.rotationGeneration == generation,
                        self.model.device?.udid == udid else { return }
                    self.isRotatingLocally = false
                    if !self.model.hasLiveStream {
                        self.setOrientation(previous, animated: true, preferredDelta: -delta)
                    }
                    self.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func rotateSingleScreen(
        udid: String, target: SimctlManager.PhysicalOrientation, delta: Double
    ) {
        let previous = model.orientation
        let pending = isRotatingLocally
        SimulatorScreenStream.logger.notice(
            "Rotate single request pose=\(target.rawValue) pending=\(pending)")
        isRotatingLocally = true
        setOrientation(target, animated: true, preferredDelta: delta)
        // Only one writer per stream. The model holds the latest desired
        // pose, so a quick reversal cannot be overwritten by an older ack.
        guard !pending else { return }
        inputSession.cancel()
        inputSession = SimulatorInputSession()
        let epoch = streamEpoch
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            var confirmed = previous
            var requested = target
            while !Task.isCancelled {
                let start = CACurrentMediaTime()
                do {
                    confirmed = try await SimctlManager.setSingleScreenPose(udid: udid, pose: requested)
                    guard !Task.isCancelled, let self, self.streamEpoch == epoch, self.model.device?.udid == udid
                    else { return }
                    let elapsed = Int((CACurrentMediaTime() - start) * 1000)
                    SimulatorScreenStream.logger.notice(
                        "Rotate single ack pose=\(confirmed.rawValue) ms=\(elapsed)")
                    if self.model.orientation != requested, self.model.orientation != confirmed {
                        requested = self.model.orientation
                        continue
                    }
                    self.model.hidError = nil
                    self.finishSingleScreenTurn(confirmed, acknowledged: true)
                } catch {
                    guard !Task.isCancelled, let self, self.streamEpoch == epoch, self.model.device?.udid == udid
                    else { return }
                    SimulatorScreenStream.logger.error("Rotate single failed, restoring pose=\(confirmed.rawValue)")
                    self.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    self.finishSingleScreenTurn(confirmed, acknowledged: false)
                }
                return
            }
        }
    }

    private func finishSingleScreenTurn(_ confirmed: SimctlManager.PhysicalOrientation, acknowledged: Bool) {
        if model.orientation != confirmed { setOrientation(confirmed, animated: true) }
        if acknowledged, model.activeIOSPanel?.integratedIDs.count == 1 {
            model.activeIOSPanel?.deviceOrientation = confirmed
        }
        screenStream?.refreshPanel(immediate: true, acknowledgedPose: acknowledged ? confirmed : nil)
        isRotatingLocally = false
        rotationTask = nil
        if model.nativeDisplayID != nil { refreshNativePanel() }
        if !model.isPresenting { refreshPreviewSoon() }
    }

    private func rotateIOS(_ udid: String, _ direction: SimctlManager.RotationDirection) {
        guard !isRotatingLocally else { return }
        isRotatingLocally = true
        let epoch = streamEpoch
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            do {
                _ = try await SimctlManager.rotate(udid: udid, direction: direction)
                guard !Task.isCancelled, let self, self.model.device?.udid == udid,
                    self.streamEpoch == epoch else { return }
                self.model.hidError = nil
                self.screenStream?.refreshPanel()
                if self.model.nativeDisplayID != nil { self.refreshNativePanel() }
                if !self.model.isPresenting { self.refreshPreviewSoon() }
            } catch {
                guard !Task.isCancelled, let self, self.model.device?.udid == udid,
                    self.streamEpoch == epoch else { return }
                self.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
            self?.isRotatingLocally = false
        }
    }

    private func toggleAppearance() {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        Task { [weak self] in
            do {
                _ = try await SimctlManager.toggleAppearance(udid: udid)
                await MainActor.run {
                    guard let self else { return }
                    self.model.hidError = nil
                    if !self.model.isPresenting {
                        self.refreshPreviewSoon()
                    }
                }
            } catch {
                await MainActor.run {
                    self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func refreshPreviewSoon() {
        guard !model.isPresenting, let target = model.actionTarget else { return }
        for delayMs in [150, 480] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard self?.model.actionTarget == target else { return }
                self?.capturePreviewNow()
            }
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        model.toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.model.toastMessage = nil
            }
        }
    }
}
