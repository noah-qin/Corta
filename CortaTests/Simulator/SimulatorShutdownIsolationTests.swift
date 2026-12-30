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
import Testing

@testable import Corta

@MainActor
struct SimulatorShutdownIsolationTests {
    @Test(arguments: ["ios", "android"])
    func shutdownResultsBelongToTheOriginalSelection(platform: String) {
        let id = platform == "ios" ? "ABCD" : "android:Twin"
        let session = UUID()
        let port = platform == "ios" ? nil : "first"
        func target(_ udid: String, _ epoch: UInt64, _ owner: UUID, _ serial: String?) -> SimulatorActionTarget {
            SimulatorActionTarget(udid: udid, platform: platform, epoch: epoch, session: owner, androidSerial: serial)
        }
        let original = target(id, 1, session, port)
        #expect(original.acceptsShutdownResult(current: original, panelOpen: true))
        #expect(!original.acceptsShutdownResult(current: original, panelOpen: false))
        #expect(!original.acceptsShutdownResult(current: nil, panelOpen: true))
        let stale = [
            target(id + "-other", 1, session, port),
            target(id, 3, session, port),
            target(id, 1, UUID(), port),
        ]
        for selection in stale {
            #expect(!original.acceptsShutdownResult(current: selection, panelOpen: true))
        }
        if platform == "android" {
            let cleared = target(id, 1, session, nil)
            let replacement = target(id, 1, session, "second")
            #expect(original.acceptsShutdownResult(current: cleared, panelOpen: true))
            #expect(!original.acceptsShutdownResult(current: replacement, panelOpen: true))
        }
    }

    @Test(arguments: ["ios", "android"], [true, false])
    func lateBootVerificationCannotAuthorizeShutdown(platform: String, replaced: Bool) async {
        let tracker = SimulatorLifecycleTracker()
        let id = platform == "ios" ? "abcd" : "android:Twin"
        let key = platform == "ios" ? "ABCD" : id
        let peer = platform == "ios" ? "1234" : "android:twin"
        tracker.markBootedByCorta(udid: peer) { true }
        tracker.markBootedByCorta(udid: id) {
            await MainActor.run {
                tracker.markShutdown(udid: key)
                if replaced { tracker.markBootedByCorta(udid: key) { true } }
            }
            return true
        }
        let stale = await tracker.verifiedBoot(key)
        let current = await tracker.verifiedBoot(id)
        let unaffected = await tracker.verifiedBoot(peer)
        #expect(stale == nil)
        #expect((current != nil) == replaced)
        #expect(unaffected != nil)
    }
}

extension SimulatorShutdownIsolationTests {
    @Test(arguments: ["ios", "android"])
    func refreshedIdentityCannotValidateAnOldManagementRequest(platform: String) async throws {
        let android = platform == "android"
        let original = CortaIPCDevice(udid: android ? "android:Twin" : "ABCD", name: "Twin",
                                      runtime: "1", state: "Shutdown", platform: platform)
        let peer = CortaIPCDevice(udid: android ? "ABCD" : "android:Twin", name: "Twin",
                                  runtime: "1", state: "Booted", platform: android ? "ios" : "android")
        let replacement = CortaIPCDevice(udid: original.udid, name: original.name,
                                         runtime: "2", state: original.state, platform: platform)
        let status = SimulatorInventoryStatus()
        let timeout = CortaIPCError(code: "TIMEOUT", message: "fixture")
        let failed = await status.refresh(previous: [original, peer]) {
            if android { return (.success([peer]), .failure(timeout)) }
            return (.failure(timeout), .success([peer]))
        }
        #expect(failed?.devices.contains(original) == true)
        #expect(!status.isSelectable(original) && status.isSelectable(peer))
        let refreshed = await status.refresh(previous: []) {
            if android { return (.success([peer]), .success([replacement])) }
            return (.success([replacement]), .success([peer]))
        }
        let rows = refreshed?.devices ?? []
        #expect(!status.isSelectable(original) && status.isSelectable(replacement))
        do {
            try SimulatorSidebarViewController.verifyManagementTarget(original, rows: rows)
            Issue.record("A new runtime accepted an old confirmation")
        } catch let error as CortaIPCError {
            #expect(error.code == "DEVICE_CHANGED")
        }
        try SimulatorSidebarViewController.verifyManagementTarget(replacement, rows: rows)
    }
}

extension SimulatorShutdownIsolationTests {
    @Test(arguments: ["ios", "android"], [true, false])
    func delayedShutdownCannotReleaseAReplacementBoot(platform: String, originallyOwned: Bool) {
        let tracker = SimulatorLifecycleTracker()
        let id = platform == "ios" ? "abcd" : "android:Twin"
        let key = platform == "ios" ? "ABCD" : id
        if originallyOwned { tracker.markBootedByCorta(udid: id) }
        let old = tracker.trackedBootID(id)
        #expect((old != nil) == originallyOwned)
        tracker.markBootedByCorta(udid: key)
        let replacement = tracker.trackedBootID(id)
        #expect(replacement != nil && replacement != old)
        #expect(!tracker.markShutdown(udid: id, ifCurrent: old))
        #expect(tracker.trackedBootID(key) == replacement)
        #expect(tracker.markShutdown(udid: key, ifCurrent: replacement))
        #expect(!tracker.isOwnedByCorta(udid: id))
        #expect(tracker.markShutdown(udid: id, ifCurrent: nil))
    }
}
