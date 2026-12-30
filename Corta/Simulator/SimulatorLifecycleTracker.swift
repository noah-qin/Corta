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

    nonisolated struct Boot: Sendable {
        let id = UUID()
        let android: AndroidLaunch?
        let matches: @Sendable () async -> Bool
    }

    nonisolated struct AndroidLaunch: Sendable {
        let process: Process
        let serial: String

        func matches(_ candidate: String) -> Bool {
            candidate == serial && process.isRunning
        }
    }

    private var boots: [String: Boot] = [:]
    private var attachments: [UUID: String] = [:]

    func attach(_ udid: String?, window: UUID) { attachments[window] = udid?.simulatorKey }

    func canClose(_ udid: String, releasing window: UUID) -> Bool {
        let key = udid.simulatorKey
        return boots[key] != nil && !attachments.contains { $0.key != window && $0.value == key }
    }

    private var warnings = Set<String>()
    func noteMigrationWarning(_ id: String) { warnings.insert(id.simulatorKey) }
    func consumeMigrationWarning(_ id: String) -> Bool { warnings.remove(id.simulatorKey) != nil }

    func markBootedByCorta(
        udid: String, android: AndroidLaunch? = nil, matches: @escaping @Sendable () async -> Bool = { false }
    ) {
        boots[udid.simulatorKey] = Boot(android: android, matches: matches)
    }

    func trackedBootID(_ udid: String) -> UUID? { boots[udid.simulatorKey]?.id }

    // A manual shutdown can start on an externally booted device. A nil
    // snapshot must not clear ownership acquired while it was in flight.
    func markShutdown(udid: String, ifCurrent expected: UUID?) -> Bool {
        guard trackedBootID(udid) == expected else { return false }
        markShutdown(udid: udid)
        return true
    }

    func markShutdown(udid: String) {
        boots[udid.simulatorKey] = nil
    }

    func isOwnedByCorta(udid: String) -> Bool {
        boots[udid.simulatorKey] != nil
    }

    func verifiedBoot(_ udid: String) async -> Boot? {
        let key = udid.simulatorKey
        guard let boot = boots[key], await boot.matches(), boots[key]?.id == boot.id else { return nil }
        return boot
    }

    func stillOwns(_ boot: Boot, udid: String) -> Bool { boots[udid.simulatorKey]?.id == boot.id }

    func drainBoots() -> [String: Boot] {
        defer { boots.removeAll() }
        return boots
    }

    func drainOwnedUDIDs() -> [String] {
        Array(drainBoots().keys)
    }
}

extension String {
    /// AVD names are case sensitive. Only normalize CoreSimulator identifiers.
    nonisolated var simulatorKey: String {
        hasPrefix("android:") ? self : uppercased()
    }
}
