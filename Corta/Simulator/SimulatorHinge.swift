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
import CortaIPC
import Foundation

/// Only CoreDevice's primary integrated screen identifies the cover.
nonisolated enum SimulatorHingeAction: Int, Sendable {
    case unfold = 180
    case fold = 0
}

extension SimulatorSidebarModel {
    var isDualScreenIOS: Bool {
        guard !isAndroid else { return false }
        if let activeIOSPanel { return activeIOSPanel.integratedIDs.count == 2 }
        if chromeProfile.displays.count == 2 { return true }
        // The list already supplied this type, even for a renamed device.
        // Avoid a short-lived raw subscription while chrome assets load.
        guard let id = device?.udid else { return false }
        return SimctlManager.deviceTypeIdentifier(for: id) == "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"
    }

    var usesNativeDuo: Bool { isDualScreenIOS && frameStyle == .device }

    func beginDisplayChange(_ id: String) -> Bool {
        guard !isChangingHinge else { return false }
        do {
            try SimulatorRecordings.shared.beginDisplayChange(id)
            isChangingHinge = true
            hidError = nil
            return true
        } catch {
            hidError = L10n.text("simulator.sidebar.displayBusy")
            return false
        }
    }

    /// The opposite action belongs to the new panel. It must never
    /// inherit the outgoing button's disabled state when the surface
    /// changes. The controller still serializes requests.
    var waitingForDisplay: Bool {
        isChangingHinge && (isAndroid || pendingHingeAction == hingeAction)
    }

    var hingeAction: SimulatorHingeAction? {
        guard isActiveBooted, !isAndroid, isPresenting || previewImage != nil else { return nil }
        return activeIOSPanel?.hingeAction
    }
}

extension SimulatorSidebarViewController {
    /// Used for the raw screen and on Xcode versions without a compatible
    /// pose provider. Verify the panel again before sending an absolute angle.
    func toggleHinge() {
        guard let action = model.hingeAction, let udid = model.device?.udid,
            model.beginDisplayChange(udid) else { return }
        hingeTask = Task { [weak self] in
            defer {
                SimulatorRecordings.shared.endDisplayChange(udid)
                if self?.model.device?.udid == udid, !Task.isCancelled {
                    self?.model.isChangingHinge = false
                    self?.hingeTask = nil
                }
            }
            do {
                let start = try await SimulatorIntegratedPanel.confirmed(udid: udid)
                let panel = try await SimulatorHIDBridge.shared.switchDisplay(action, udid: udid, from: start)
                guard !Task.isCancelled, let self, self.model.device?.udid == udid else { return }
                self.applyDisplay(panel)
                self.screenStream?.selectPanel(panel)
                if !self.model.isPresenting { self.refreshPreviewSoon() }
            } catch {
                guard !Task.isCancelled, let self, self.model.device?.udid == udid else { return }
                self.screenStream?.refreshPanel()
                self.model.hidError = L10n.text("simulator.sidebar.hingeFailed")
            }
        }
    }
}
