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
import Testing

@testable import Corta

@MainActor
struct SimulatorDeviceInventoryTests {
    private let ios = CortaIPCDevice(udid: "ABC", name: "iPhone", runtime: "iOS", state: "Booted")
    private let android = CortaIPCDevice(udid: "android:Pixel", name: "Pixel", runtime: "Android",
                                         state: "Booted", platform: "android")
    private let timeout = CortaIPCError(code: "SIMCTL_TIMEOUT", message: "timeout")
    private let offline = CortaIPCError(code: "ADB_LIST_FAILED", message: "offline")

    @Test func partialFailureWithoutCacheNeverAttachesTheOtherPlatform() async throws {
        let status = SimulatorInventoryStatus()
        let result = await status.refresh(previous: []) { [timeout, android] in
            (.failure(timeout), .success([android]))
        }
        let snapshot = try #require(result)
        #expect(status.ios == .failed("timeout", cached: false))
        #expect(status.android == .available)
        #expect(status.isSelectable(android))
        #expect(snapshot.devices == [android])
        #expect(snapshot.selection(among: snapshot.devices, current: nil, preferredUDID: nil,
                                   autoAttachBooted: true) == .replace([], attach: false))
        #expect(snapshot.selection(among: snapshot.devices, current: ios, preferredUDID: nil,
                                   autoAttachBooted: true) == .preserve)
        #expect(snapshot.selection(among: snapshot.devices, current: android, preferredUDID: nil,
                                   autoAttachBooted: false) == .reconcile(android))
    }

    @Test func simultaneousFailureRetainsRowsButOnlyAConfirmedRetryRestoresSelection() async throws {
        let status = SimulatorInventoryStatus()
        _ = await status.refresh(previous: []) { [ios, android] in
            (.success([ios]), .success([android]))
        }
        #expect(status.ios == .available)
        #expect(status.android == .available)
        let result = await status.refresh(previous: []) { [timeout, offline] in
            (.failure(timeout), .failure(offline))
        }
        let snapshot = try #require(result)
        #expect(status.ios == .failed("timeout", cached: true))
        #expect(status.android == .failed("offline", cached: true))
        #expect(snapshot.devices == [ios, android])
        #expect(!status.isSelectable(ios))
        #expect(!status.isSelectable(android))
        #expect(snapshot.selection(among: snapshot.devices, current: android, preferredUDID: ios.udid,
                                   autoAttachBooted: true) == .preserve)
        var inactive = ios
        inactive.state = "Shutdown"
        #expect(snapshot.selection(among: snapshot.devices, current: inactive, preferredUDID: nil,
                                   autoAttachBooted: false) == .replace([], attach: false))
        let retry = await status.refresh(previous: []) { [ios] in (.success([ios]), .success([])) }
        let restored = try #require(retry)
        #expect(restored.devices == [ios])
        #expect(status.ios == .available)
        #expect(status.android == .empty)
        #expect(status.isSelectable(ios))
        #expect(!status.isSelectable(android))
        #expect(restored.selection(among: restored.devices, current: nil, preferredUDID: "abc",
                                   autoAttachBooted: false) == .select(ios))
        #expect(restored.selection(among: restored.devices, current: nil, preferredUDID: android.udid,
                                   autoAttachBooted: false) == .replace([], attach: false))
    }

    @Test func unavailableToolsEmptyResultsAndFailuresAreDistinct() async throws {
        let status = SimulatorInventoryStatus()
        _ = await status.refresh(previous: []) {
            (.failure(CortaIPCError(code: "XCRUN_MISSING", message: "missing")), nil)
        }
        #expect(status.ios == .missingTools)
        #expect(status.android == .missingTools)
        _ = await status.refresh(previous: []) { (.success([]), .success([])) }
        #expect(status.ios == .empty)
        #expect(status.android == .empty)
        let result = await status.refresh(previous: []) { [ios, offline] in
            (.success([ios]), .failure(offline))
        }
        let snapshot = try #require(result)
        #expect(status.android == .failed("offline", cached: false))
        #expect(snapshot.selection(among: snapshot.devices, current: android, preferredUDID: nil,
                                   autoAttachBooted: true) == .preserve)
        #expect(snapshot.selection(among: snapshot.devices, current: nil, preferredUDID: nil,
                                   autoAttachBooted: true) == .replace([], attach: false))
    }

    @Test func launchCompletionInvalidatesAnEarlierScan() async {
        let registry = SimulatorDeviceRegistry()
        let status = registry.inventoryStatus
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let revision = registry.launchRevision
        let scan = Task {
            await status.refresh(previous: []) {
                started.continuation.finish()
                for await _ in release.stream { break }
                return (.success([]), .success([]))
            }
        }
        for await _ in started.stream { break }
        let launch = registry.launch(ios) {}
        #expect(registry.includingLaunches([]).first?.state == "Booting")
        await launch.value
        #expect(registry.launchRevision == revision + 1)
        _ = await status.refresh(previous: []) { [ios] in (.success([ios]), .success([])) }
        release.continuation.finish()
        let expired = await scan.value
        #expect(expired == nil)
        #expect(status.isSelectable(ios))
        #expect(status.ios == .available)
    }

    @Test func staleIOSCacheCannotCompeteWithFreshAndroidRows() async throws {
        let status = SimulatorInventoryStatus()
        let result = await status.refresh(previous: [ios]) { [timeout, android] in
            (.failure(timeout), .success([android]))
        }
        let snapshot = try #require(result)
        #expect(status.ios == .failed("timeout", cached: true))
        #expect(snapshot.devices == [ios, android])
        #expect(!status.isSelectable(ios))
        #expect(status.isSelectable(android))
        #expect(snapshot.selection(among: snapshot.devices, current: nil, preferredUDID: ios.udid,
                                   autoAttachBooted: true) == .replace([], attach: false))
        #expect(snapshot.selection(among: snapshot.devices, current: ios, preferredUDID: nil,
                                   autoAttachBooted: true) == .preserve)
    }

    @Test func invalidationAndCancellationDiscardLateReplies() async {
        let status = SimulatorInventoryStatus()
        for cancel in [false, true] {
            let started = AsyncStream<Void>.makeStream()
            let release = AsyncStream<Void>.makeStream()
            let old = Task {
                await status.refresh(previous: []) { [timeout] in
                    started.continuation.finish()
                    for await _ in release.stream { break }
                    return (.failure(timeout), .success([]))
                }
            }
            for await _ in started.stream { break }
            if cancel {
                old.cancel()
            } else {
                status.invalidate()
                _ = await status.refresh(previous: []) { [ios] in (.success([ios]), .success([])) }
            }
            release.continuation.finish()
            let discarded = await old.value
            #expect(discarded == nil)
            #expect(status.ios == .available)
            #expect(status.android == .empty)
            #expect(status.isSelectable(ios))
        }
    }
}
