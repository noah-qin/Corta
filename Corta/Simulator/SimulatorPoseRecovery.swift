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

import CoreGraphics
import Foundation

/// An established HID connection can accept native animation events
/// without moving the hinge. Retry once with an absolute angle only if
/// no mechanical movement has been observed since the original tap.
@MainActor struct SimulatorPoseRecovery {
    private weak var model: SimulatorSidebarModel?
    private let session: UUID
    private let revision: UInt64
    let target: SimulatorNativePose

    init?(model: SimulatorSidebarModel, start: CGPoint, end: CGPoint) {
        guard let target = Self.button(at: start), Self.button(at: end) == target,
            let pose = model.nativePose, pose != target, model.nativePoseInput == true,
            model.nativeControlsReady else { return nil }
        self.model = model
        self.target = target
        SimulatorFrameTrace.event("pose-watch \(target) \(ProcessInfo.processInfo.systemUptime)")
        session = model.nativeSession
        revision = model.nativePoseRevision
    }

    // The gesture belongs to the unpadded, four-symbol HStack. Exclude
    // the rotate button, inter-button gaps and drags to a different pose.
    static func button(at point: CGPoint) -> SimulatorNativePose? {
        guard (0..<22).contains(point.y) else { return nil }
        switch point.x {
        case 34..<66: return .closed
        case 68..<100: return .partial
        case 102..<134: return .open
        default: return nil
        }
    }

    func pending(udid: String) -> Bool {
        guard let model, !Task.isCancelled, model.nativeSession == session,
            model.nativeDisplayID == udid, model.nativePoseRevision == revision,
            model.nativePoseInput == true, model.nativeControlsReady,
            !model.isChangingHinge, !model.isRecording,
            !SimulatorRecordings.shared.blocksPose(udid) else { return false }
        return true
    }

    func check(udid: String) async {
        guard pending(udid: udid) else { return }
        do {
            let client = SimulatorDTUHIDClient.shared
            try await client.preparePoseChannel(udid: udid)
            guard pending(udid: udid) else { return }
            SimulatorFrameTrace.event("pose-retry \(target) \(ProcessInfo.processInfo.systemUptime)")
            try await client.restorePose(target, udid: udid)
        } catch {
            if pending(udid: udid) { model?.hidError = L10n.text("simulator.sidebar.hingeFailed") }
        }
    }
}
