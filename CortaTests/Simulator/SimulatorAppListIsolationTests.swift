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
struct SimulatorAppListIsolationTests {
    @Test(arguments: [true, false])
    func conflictingPackageTypesNeverPermitUninstall(systemFirst: Bool) throws {
        let user = SimulatorCommand.Output(status: 0, stdout: Data("""
            package:org.system.demo
            package:org.user.demo
            package:org.user.demo
            """.utf8), stderr: Data())
        let system = SimulatorCommand.Output(status: 0, stdout: Data("""
            package:org.system.demo
            package:org.system.demo
            """.utf8), stderr: Data())
        let rows = try AndroidEmulatorManager.installedApps(user: user, system: system)
        let stale = try #require(rows.first { !$0.isSystem && $0.bundleID == "org.system.demo" })
        let apps = AndroidEmulatorManager.uniqueInstalledApps(systemFirst ? Array(rows.reversed()) : rows)
        let inventory = SimulatorAppInventory(apps: apps)
        #expect(apps.count == 2)
        #expect(apps.allSatisfy { $0.name == "demo" })
        #expect(!inventory.canUninstall(stale))
        #expect(apps.filter { inventory.canUninstall($0) }.map(\.bundleID) == ["org.user.demo"])
        #expect(apps.filter(\.isSystem).map(\.bundleID) == ["org.system.demo"])
    }
}

extension SimulatorAppListIsolationTests {
    @Test func appTargetRequiresBothLiveNameAndCurrentPort() throws {
        func validate(_ name: String, _ cache: String?) throws {
            try AndroidEmulatorManager.validateAppTarget(
                udid: "android:Twin", serial: "first", runningName: name, cached: cache)
        }
        try validate("Twin", "first")
        for (name, cache) in [("twin", "first"), ("Twin", "next"), ("Twin", nil)] {
            do {
                try validate(name, cache)
                Issue.record("A stale application target was accepted")
            } catch let error as CortaIPCError {
                #expect(error.code == "NO_BOOTED_DEVICE")
            }
        }
    }
}
