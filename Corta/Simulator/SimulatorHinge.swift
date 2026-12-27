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

/// The first integrated panel in the device profile is the cover. External
/// displays and the user-editable simulator name are irrelevant here.
nonisolated enum SimulatorHingeAction: Int, Sendable {
    case unfold = 180
    case fold = 0
}

extension SimulatorSidebarModel {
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

    var hingeAction: SimulatorHingeAction? {
        guard isActiveBooted, !isAndroid, chromeProfile.displays.count == 2 else { return nil }
        let size = hasLiveStream ? liveSurfaceSize : previewImage?.size ?? .zero
        guard size.width > 0, size.height > 0 else { return nil }
        return chromeProfile.display(matching: size).screenID == chromeProfile.displays[0].screenID ? .unfold : .fold
    }
}

extension SimulatorSidebarViewController {
    func toggleHinge() {
        guard let action = model.hingeAction else { return }
        changePose(action, orientation: model.orientation, inner: action == .unfold)
    }

    func changePose(
        _ action: SimulatorHingeAction?, orientation: SimctlManager.PhysicalOrientation, inner: Bool
    ) {
        guard model.isDualScreenIOS, model.isActiveBooted,
            let udid = model.device?.udid, model.beginDisplayChange(udid) else { return }
        let target = model.chromeProfile.displays[inner ? 1 : 0].screenID
        hingeTask = Task { [weak self] in
            defer { SimulatorRecordings.shared.endDisplayChange(udid) }
            let changed = await SimulatorHIDBridge.shared.changePose(
                action, udid: udid, target: target, orientation: orientation, inner: inner)
            guard !Task.isCancelled, let self, self.model.device?.udid == udid else { return }
            defer {
                self.model.isChangingHinge = false
                self.hingeTask = nil
            }
            guard let panel = changed else {
                self.model.hidError = L10n.text("simulator.sidebar.hingeFailed")
                return
            }
            if let actual = SimctlManager.PhysicalOrientation(rawValue: panel.orientation) {
                self.knownOrientations[udid.simulatorKey] = actual
                self.setOrientation(actual, animated: action == nil, animateSidebar: true)
            }
            self.screenStream?.selectPanel(panel)
            if !self.model.hasLiveStream {
                self.refreshPreviewSoon()
            } else if let action, self.model.hingeAction == action {
                // Some runtimes report the new backlight before publishing
                // the surface. Reattach only when a callback was missed.
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, self.model.device?.udid == udid else { return }
                if self.model.hingeAction == action { self.retryStream() }
            }
        }
    }
}
