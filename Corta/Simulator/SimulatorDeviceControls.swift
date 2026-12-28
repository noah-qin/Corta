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

/// A menu may outlive its original selection or hinge posture. Keep the
/// offered action, then check it again against the live model at dispatch.
struct SimulatorDeviceControls {
    enum Action {
        case input, rotate, display, hinge
    }

    let target: SimulatorActionTarget?
    let waiting: Bool
    let changing: Bool
    let recordingBlocksPose: Bool
    let serial: String?
    let hingeAction: SimulatorHingeAction?

    func allows(_ action: Action) -> Bool {
        guard let target, !waiting else { return false }
        switch action {
        case .input: return true
        case .rotate: return !changing
        case .display: return target.isAndroid && serial != nil && !changing && !recordingBlocksPose
        case .hinge:
            guard hingeAction != nil else { return false }
            return target.isAndroid ? allows(.display) : !changing && !recordingBlocksPose
        }
    }

    func accepts(_ action: Action, current: Self) -> Bool {
        guard target == current.target, allows(action), current.allows(action) else { return false }
        // Keys can resolve a missing serial on demand. A known serial, however,
        // must never follow the same AVD name to a replacement emulator.
        guard serial == nil || serial == current.serial else { return false }
        return action != .hinge || hingeAction == current.hingeAction
    }

    @MainActor
    func perform(_ action: Action, on model: SimulatorSidebarModel, _ work: () -> Void) {
        guard accepts(action, current: model.deviceControls) else { return }
        work()
    }

    @MainActor
    func press(_ key: AndroidEmulatorManager.HardwareKey, on model: SimulatorSidebarModel) {
        guard target?.isAndroid == true else { return }
        perform(.input, on: model) { model.onAndroidKey?(key, .press) }
    }

    @MainActor
    func toggleHinge(on model: SimulatorSidebarModel, action: SimulatorHingeAction) {
        guard hingeAction == action else { return }
        if target?.isAndroid == true {
            applyAndroidControl(on: model, action: .hinge) {
                try await AndroidEmulatorControl.setPosture(action == .unfold ? .open : .closed, serial: $0)
            }
        } else {
            perform(.hinge, on: model) { model.onToggleHinge?() }
        }
    }
}

extension SimulatorSidebarModel {
    var deviceControls: SimulatorDeviceControls {
        let target = actionTarget
        let serial = isAndroid ? target.flatMap { AndroidEmulatorManager.cachedSerial(for: $0.udid) } : nil
        var action = hingeAction
        if hasAndroidHinge, let androidPosture {
            action = androidPosture == .closed ? .unfold : .fold
        }
        return SimulatorDeviceControls(
            target: target, waiting: deviceDisplayWaiting, changing: isChangingHinge,
            recordingBlocksPose: recordingBlocksPose, serial: serial, hingeAction: action)
    }
}
