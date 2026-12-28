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
import Observation

nonisolated struct SimulatorDeviceInventory: Sendable {
    typealias Listing = Result<[CortaIPCDevice], Error>

    let ios: SimulatorCatalogStatus
    let android: SimulatorCatalogStatus
    let devices: [CortaIPCDevice]

    init(ios: Listing, android: Listing?, previous: [CortaIPCDevice]) {
        let cachedIOS = previous.filter { $0.platform == "ios" }
        let cachedAndroid = previous.filter { $0.platform == "android" }
        let iosRows: [CortaIPCDevice]
        switch ios {
        case .success(let rows):
            self.ios = .init(isEmpty: rows.isEmpty)
            iosRows = rows
        case .failure(let error):
            self.ios = .init(iosError: error, cached: !cachedIOS.isEmpty)
            iosRows = cachedIOS
        }
        switch android {
        case .success(let rows):
            self.android = .init(isEmpty: rows.isEmpty)
            devices = iosRows + rows
        case .failure(let error):
            let detail = (error as? CortaIPCError)?.message ?? error.localizedDescription
            self.android = .failed(detail, cached: !cachedAndroid.isEmpty)
            devices = iosRows + cachedAndroid
        case nil:
            self.android = .missingTools
            devices = iosRows + cachedAndroid
        }
    }

    func isCurrent(_ device: CortaIPCDevice) -> Bool {
        (device.platform == "android" ? android : ios).isCurrent
    }

    /// A missing optional SDK is normal on single-platform installations.
    /// A failed scan cannot establish which platform has a running device.
    var allowsAutomaticSelection: Bool {
        if case .failed = ios { return false }
        if case .failed = android { return false }
        return true
    }
}

/// Share one scan across windows. A launch completion invalidates any scan
/// already in flight, even when the old command ignores cancellation.
@MainActor
@Observable
final class SimulatorInventoryStatus {
    typealias Listing = SimulatorDeviceInventory.Listing
    @ObservationIgnored private var scan: Task<SimulatorDeviceInventory, Never>?
    @ObservationIgnored private var generation = 0
    private var latest: SimulatorDeviceInventory?

    var ios: SimulatorCatalogStatus { latest?.ios ?? .idle }
    var android: SimulatorCatalogStatus { latest?.android ?? .idle }

    func isSelectable(_ device: CortaIPCDevice) -> Bool {
        guard let latest else { return true }
        return latest.isCurrent(device) && latest.devices.contains(device)
    }

    func invalidate() {
        generation &+= 1
        scan = nil
    }

    func refresh(
        previous: [CortaIPCDevice],
        load: @escaping @Sendable () async -> (Listing, Listing?)
    ) async -> SimulatorDeviceInventory? {
        let task: Task<SimulatorDeviceInventory, Never>
        if let scan {
            task = scan
        } else {
            generation &+= 1
            let cached = latest?.devices ?? previous
            task = Task {
                let (ios, android) = await load()
                return SimulatorDeviceInventory(ios: ios, android: android, previous: cached)
            }
            scan = task
        }
        let ticket = generation
        let result = await task.value
        guard ticket == generation else { return nil }
        scan = nil
        guard !Task.isCancelled else { return nil }
        latest = result
        return result
    }
}

nonisolated extension SimulatorDeviceInventory {
    enum Selection: Equatable {
        case select(CortaIPCDevice)
        case reconcile(CortaIPCDevice)
        case preserve
        case replace([CortaIPCDevice], attach: Bool)
    }

    /// Only an authoritative scan may retire a running device. Cached rows
    /// are visible for context, never candidates for automatic attachment.
    func selection(
        among rows: [CortaIPCDevice],
        current: CortaIPCDevice?,
        preferredUDID: String?,
        autoAttachBooted: Bool
    ) -> Selection {
        let fresh = rows.filter(isCurrent)
        if let preferredUDID, let preferred = fresh.first(where: {
            $0.udid.simulatorKey == preferredUDID.simulatorKey
        }) {
            return .select(preferred)
        }
        if let current {
            guard isCurrent(current) else {
                return current.state == "Shutdown" ? .replace([], attach: false) : .preserve
            }
            if let match = fresh.first(where: { $0.udid.simulatorKey == current.udid.simulatorKey }) {
                return .reconcile(match)
            }
        }
        guard allowsAutomaticSelection, preferredUDID == nil else { return .replace([], attach: false) }
        return .replace(fresh, attach: current != nil || autoAttachBooted)
    }
}
