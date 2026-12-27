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

import DeviceKit
import Foundation
import SwiftUI

@_silgen_name("CortaNativePoseControlsV1")
@MainActor public func makeNativePoseControls(
    _ deviceID: UUID, _ onError: @escaping @MainActor @Sendable (Error) -> Void
) -> [AnyView] {
    guard let providers = PluginManager.shared.actionBarControlProviders as? any Sequence else { return [] }
    for entry in providers {
        guard let provider = entry as? any ActionBarControlProvider,
            provider.identifier == "com.apple.dt.coredevicepop.actionbar.v68",
            String(reflecting: type(of: provider)) == "CoreDevicePopDeviceKitExtension.PosesActionBarControlProvider"
        else { continue }
        let controls = provider.controls(deviceID: deviceID, onError: onError)
        let prefix = "com.apple.dt.coredevicepop.actionbar.control.v68."
        guard let rotate = controls.first(where: { $0.id.id == prefix + "rotate" }),
            let poses = controls.first(where: { $0.id.id == prefix + "poses" })
        else { return [] }
        return [rotate.view, poses.view]
    }
    return []
}
