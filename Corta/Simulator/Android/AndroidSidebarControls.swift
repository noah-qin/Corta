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
import SwiftUI

/// Physical rotation changes the emulated sensor. Only the separate
/// WindowManager lock actions explicitly change the guest's rotation policy.
struct AndroidSidebarControls: View {
    @Bindable var model: SimulatorSidebarModel
    let controls: SimulatorDeviceControls

    var body: some View {
        if let id = controls.target?.udid, let sizes = AndroidEmulatorManager.metadata(for: id)?.modeSizes,
            sizes.count > 1 {
            Menu(L10n.text("simulator.sidebar.displayMode")) {
                ForEach(sizes.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { mode in
                    if let size = sizes[mode], model.androidGeometry?.supports(size) != false {
                        let title = "\(String(describing: mode).capitalized)  \(Int(size.width)) × \(Int(size.height))"
                        Button(title) {
                            guard mode != model.androidDisplay.mode, model.androidGeometry?.supports(size) != false
                            else { return }
                            controls.applyAndroidControl(on: model) {
                                try await AndroidEmulatorControl.setDisplayMode(mode, serial: $0, udid: id)
                            }
                        }.disabled(model.androidDisplay.mode == mode)
                    }
                }
            }
        }
        if model.hasAndroidHinge {
            if let action = controls.hingeAction {
                Button(L10n.text(action == .unfold ? "simulator.sidebar.unfold" : "simulator.sidebar.fold")) {
                    controls.toggleHinge(on: model, action: action)
                }.disabled(!controls.allows(.hinge))
            }
            Button(L10n.text("simulator.sidebar.halfOpen")) {
                controls.applyAndroidControl(on: model) {
                    try await AndroidEmulatorControl.setPosture(.halfOpen, serial: $0)
                }
            }
            Menu(L10n.text("simulator.sidebar.hingeAngle")) {
                ForEach([0, 30, 45, 60, 90, 120, 135, 150, 180], id: \.self) { value in
                    Button("\(value)°") {
                        controls.applyAndroidControl(on: model) {
                            try await AndroidEmulatorControl.hinge(Double(value), serial: $0)
                        }
                    }
                }
            }
        }
        Menu(L10n.text("simulator.sidebar.rotationLock")) {
            ForEach(0..<4) { quarter in
                policyButton("\(quarter * 90)°", .locked(quarter))
            }
            policyButton(L10n.text("simulator.sidebar.autoRotate"), .automatic)
        }
    }

    private func policyButton(_ title: String, _ policy: AndroidRotationPolicy) -> some View {
        Button {
            guard let target = controls.target else { return }
            let failure = L10n.text("simulator.sidebar.rotationUnconfirmed")
            controls.applyAndroidControl(on: model) { serial in
                guard await MainActor.run(body: {
                    guard model.actionTarget == target else { return false }
                    model.rotationPolicyVersion &+= 1
                    model.androidRotationPolicy = nil
                    return true
                }) else { return }
                do {
                    try await policy.apply(serial: serial, udid: target.udid)
                } catch {
                    throw CortaIPCError(code: "ROTATION_UNCONFIRMED",
                                        message: failure)
                }
                await MainActor.run {
                    guard model.actionTarget == target else { return }
                    model.androidRotationPolicy = policy
                    model.hidError = nil
                    model.onShowToast?(title)
                }
            }
        } label: {
            if model.androidRotationPolicy == policy { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

extension SimulatorDeviceControls {
    @MainActor @discardableResult
    func applyAndroidControl(
        on model: SimulatorSidebarModel, action: Action = .display,
        _ work: @escaping @Sendable (String) async throws -> Void
    ) -> Task<Void, Never>? {
        guard let target, target.isAndroid, let serial, accepts(action, current: model.deviceControls),
            model.beginDisplayChange(target.udid) else { return nil }
        return Task {
            defer {
                SimulatorRecordings.shared.endDisplayChange(target.udid)
                if model.device?.udid == target.udid { model.isChangingHinge = false }
            }
            let current = model.deviceControls
            guard current.target == target, current.serial == serial,
                action != .hinge || current.hingeAction == hingeAction else { return }
            do {
                try await work(serial)
            } catch {
                guard model.actionTarget == target else { return }
                model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
            }
        }
    }
}
