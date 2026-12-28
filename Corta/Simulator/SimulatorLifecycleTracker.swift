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

import Foundation

/// Tracks which simulators were booted by Corta itself so closing a
/// terminal window or quitting Corta only shuts down Corta-owned devices and
/// never interrupts simulators started externally in Xcode or DeviceHub.
@MainActor
final class SimulatorLifecycleTracker {
    static let shared = SimulatorLifecycleTracker()

    private var cortaOwnedUDIDs: Set<String> = []
    private var attachments: [UUID: String] = [:]

    func attach(_ udid: String?, window: UUID) { attachments[window] = udid?.simulatorKey }

    func canClose(_ udid: String, releasing window: UUID) -> Bool {
        let key = udid.simulatorKey
        return cortaOwnedUDIDs.contains(key) && !attachments.contains { $0.key != window && $0.value == key }
    }

    private var warnings = Set<String>()
    func noteMigrationWarning(_ id: String) { warnings.insert(id.simulatorKey) }
    func consumeMigrationWarning(_ id: String) -> Bool { warnings.remove(id.simulatorKey) != nil }

    func markBootedByCorta(udid: String) {
        cortaOwnedUDIDs.insert(udid.simulatorKey)
    }

    func markShutdown(udid: String) {
        cortaOwnedUDIDs.remove(udid.simulatorKey)
    }

    func isOwnedByCorta(udid: String) -> Bool {
        cortaOwnedUDIDs.contains(udid.simulatorKey)
    }

    func drainOwnedUDIDs() -> [String] {
        let drained = Array(cortaOwnedUDIDs)
        cortaOwnedUDIDs.removeAll()
        return drained
    }
}

extension String {
    /// AVD names are case sensitive. Only normalize CoreSimulator identifiers.
    nonisolated var simulatorKey: String {
        hasPrefix("android:") ? self : uppercased()
    }
}
