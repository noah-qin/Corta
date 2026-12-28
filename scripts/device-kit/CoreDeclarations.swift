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

import CoreDeviceUtilities
import Foundation

// Resilient declarations used to compile the optional canvas adapter.
// The runtime methods belong to the installed Apple frameworks.
public protocol DeviceCapability {
    associatedtype ProtocolType
}

public struct CapabilityStaticMember<Capability> {}
public struct HIDDeviceCapability {}
public struct CoreDeviceError: Error {}

public struct VendorDefinedHIDCapability: DeviceCapability {
    public typealias ProtocolType = any HIDVendorDefined
}

public protocol HIDVendorDefined {
    func sendBarrier()
}

extension CapabilityStaticMember where Capability == HIDDeviceCapability {
    public static var vendorDefined: CapabilityStaticMember<VendorDefinedHIDCapability> { fatalError() }
}

open class RemoteDevice: @unchecked Sendable {
    open func getImplementation<Capability: DeviceCapability>(
        for capability: CapabilityStaticMember<Capability>
    ) async throws -> Capability.ProtocolType { fatalError() }
}

public struct DeviceMotionManager: Sendable {
    public func monitorHingeAngle(config: HingeAngleStreamConfig) async throws(CoreDeviceError)
        -> AsyncThrowingStream<[DeviceHingeAngleSnapshot], Error> { fatalError() }
}

public protocol MonitorMotionProtocol: Sendable {
    func motionManager() async throws(CoreDeviceError) -> DeviceMotionManager
}

public struct MonitorMotionCapability: DeviceCapability {
    public typealias ProtocolType = any MonitorMotionProtocol
}

extension CapabilityStaticMember where Capability: DeviceCapability {
    public static var monitorMotion: CapabilityStaticMember<MonitorMotionCapability> { fatalError() }
}
