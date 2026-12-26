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
    func syncPhysicalOrientation(_ orientation: SimctlManager.PhysicalOrientation, udid: String) async {
        guard model.device?.udid == udid else { return }
        if model.isDualScreenIOS {
            guard let panel = await SimulatorIntegratedPanel.current(udid: udid),
                let display = SimctlManager.PhysicalOrientation(rawValue: panel.orientation),
                model.device?.udid == udid else { return }
            syncOrientation(display)
        } else {
            syncOrientation(orientation)
        }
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
        if model.isDualScreenIOS {
            guard let next = model.hingeAction else { return }
            changePose(nil, orientation: predicted, inner: next == .fold)
            return
        }
        let delta: Double = direction == .right ? 90 : -90
        rotationGeneration &+= 1
        let generation = rotationGeneration
        isRotatingLocally = true
        setOrientation(predicted, animated: true, preferredDelta: delta)
        Task { [weak self] in
            do {
                let actual: SimctlManager.PhysicalOrientation? = isAndroid
                    ? try await AndroidEmulatorManager.rotate(udid: udid, direction: direction)
                    : try await SimctlManager.rotate(udid: udid, direction: direction)
                await MainActor.run {
                    guard let self, self.rotationGeneration == generation else { return }
                    self.isRotatingLocally = false
                    self.model.hidError = nil
                    self.knownOrientations[udid.simulatorKey] = actual ?? predicted
                    if let actual, actual != predicted {
                        self.setOrientation(actual, animated: true)
                    }
                    if !self.model.hasLiveStream {
                        self.refreshPreviewSoon()
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.rotationGeneration == generation else { return }
                    self.isRotatingLocally = false
                    self.setOrientation(previous, animated: true, preferredDelta: -delta)
                    self.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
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
                    if !self.model.hasLiveStream {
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
        guard !model.hasLiveStream else { return }
        for delayMs in [150, 480] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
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
