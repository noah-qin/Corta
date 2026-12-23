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

/// Tracks which iOS/iPadOS simulators were booted by Corta itself so closing a
/// terminal window or quitting Corta only shuts down Corta-owned devices and
/// never interrupts simulators started externally in Xcode or DeviceHub.
@MainActor
final class SimulatorLifecycleTracker {
    static let shared = SimulatorLifecycleTracker()

    private var cortaOwnedUDIDs: Set<String> = []

    func markBootedByCorta(udid: String) {
        cortaOwnedUDIDs.insert(udid.uppercased())
    }

    func markShutdown(udid: String) {
        cortaOwnedUDIDs.remove(udid.uppercased())
    }

    func isOwnedByCorta(udid: String) -> Bool {
        cortaOwnedUDIDs.contains(udid.uppercased())
    }

    func drainOwnedUDIDs() -> [String] {
        let drained = Array(cortaOwnedUDIDs)
        cortaOwnedUDIDs.removeAll()
        return drained
    }
}
