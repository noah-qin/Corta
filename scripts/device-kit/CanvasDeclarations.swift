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

import CoreDevice
import Foundation
import SwiftUI

// This second, optional adapter can fail to load without disabling the
// rotation and hinge controls in the DeviceKit action bar.
public final class ObservedDeviceManager {
    @MainActor public static var shared: ObservedDeviceManager { fatalError() }
    public var devices: Set<ObservedDevice> { fatalError() }
}

public final class ObservedDevice: Hashable {
    public var deviceIdentifier: UUID { fatalError() }
    public var device: RemoteDevice { fatalError() }
    public static func == (lhs: ObservedDevice, rhs: ObservedDevice) -> Bool { fatalError() }
    public func hash(into hasher: inout Hasher) { fatalError() }
}

extension EnvironmentValues {
    public var deviceCanvasZoom: CGFloat {
        get { fatalError() }
        set {
            _ = newValue
            fatalError()
        }
    }

    public var isInDeviceCanvas: Bool {
        get { fatalError() }
        set {
            _ = newValue
            fatalError()
        }
    }
}
