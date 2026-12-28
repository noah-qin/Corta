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

import CortaIPC
import Foundation
import Synchronization

nonisolated extension SimulatorHIDBridge {
    /// The renderer and CLI publish only targets selected by devicectl.
    func resolveTouchPanel(for udid: String) -> SimulatorIntegratedPanel? {
        state.withLock { $0.touchTargets[udid.uppercased()] }
    }

    @concurrent func inputPanel(for udid: String) async throws -> SimulatorIntegratedPanel {
        let active = try await SimulatorIntegratedPanel.confirmed(udid: udid)
        setTouchPanel(active, for: udid)
        return active
    }

    /// Headless/compatibility hinge control. The native toolbar instead
    /// uses Apple's own pose provider. Neither path writes an orientation.
    @concurrent func switchDisplay(
        _ action: SimulatorHingeAction, udid: String, from before: SimulatorIntegratedPanel
    ) async throws -> SimulatorIntegratedPanel {
        guard let next = before.hingeAction else {
            throw CortaIPCError(code: "UNSUPPORTED", message: "This device has no confirmed hinge.")
        }
        guard next == action else { return before }
        await SimulatorPreviewDisplay.shared.invalidate(udid)
        try SimulatorDTUHIDClient.shared.setHinge(action, udid: udid)
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            try Task.checkCancellation()
            if let after = await SimulatorIntegratedPanel.current(udid: udid, timeout: 5),
                after.primaryID == before.primaryID, Set(after.integratedIDs) == Set(before.integratedIDs),
                after.id != before.id, after.hingeAction != nil {
                setTouchPanel(after, for: udid)
                return after
            }
            try await Task.sleep(for: .milliseconds(120))
        } while ContinuousClock.now < deadline
        try Task.checkCancellation()
        throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Could not confirm the new display.")
    }
}
