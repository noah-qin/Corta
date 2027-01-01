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
struct SimulatorCLIPermissionTests {
    @Test(arguments: ["ios", "android"])
    func guardedRunAfterInstallRestriction(platform: String) throws {
        let id = platform == "ios" ? UUID().uuidString : "android:" + UUID().uuidString
        let path = platform == "ios" ? "/fixture/Demo.app" : "/fixture/Demo.apk"
        let args = ["sim", "run", "--platform", platform, "--expect-udid", id, "--bundle-id", "org.example.demo"]
        guard case let .operation(.simRun, launch, _) = try CortaCLICommand.parse(args).get(),
            case let .operation(.simRun, install, _) = try CortaCLICommand.parse(args + ["--app", path]).get()
        else {
            Issue.record("Guarded run must preserve the operation and its arguments")
            return
        }
        #expect(launch.app == nil && launch.bundleId == "org.example.demo")
        #expect(install.app == path && install.bundleId == launch.bundleId)
        for params in [launch, install] {
            #expect(params.platform == platform && params.expectedUDID == id)
        }

        var config = Configuration()
        config.simulatorCLI = true
        let auth = SimulatorAuthorization()
        defer { auth.revoke() }
        auth.grant([.input, .install, .capture], configuration: config)
        let deadline = try #require(auth.deadline)
        #expect(CortaIPCRouter.allows(.simRun, install, configuration: auth.effective(config)))

        config.simulatorCLIInstall = false
        auth.restrict(to: config)
        config.simulatorCLIInstall = true
        auth.restrict(to: config)
        #expect(auth.deadline == deadline)
        #expect(auth.active() == [.input, .capture])
        let remaining = auth.effective(config)
        #expect(CortaIPCRouter.allows(.simRun, launch, configuration: remaining))
        #expect(!CortaIPCRouter.allows(.simRun, install, configuration: remaining))
        #expect(CortaIPCRouter.allows(.simInspect, CortaIPCParams(), configuration: remaining))
        let expired = auth.effective(config, at: deadline)
        #expect(!CortaIPCRouter.allows(.simRun, launch, configuration: expired))

        auth.grant([.install], configuration: config)
        #expect(auth.active().isEmpty)
        #expect(!CortaIPCRouter.allows(.simRun, install, configuration: auth.effective(config)))
        auth.grant([.input, .install], configuration: config)
        #expect(CortaIPCRouter.allows(.simRun, install, configuration: auth.effective(config)))
    }

    enum Withdrawal: CaseIterable { case reset, disableCLI }

    @Test(arguments: Withdrawal.allCases)
    func pendingCaptureCannotResumeAfterWithdrawal(_ withdrawal: Withdrawal) throws {
        var config = Configuration()
        config.simulatorCLI = true
        let auth = SimulatorAuthorization()
        defer { auth.revoke() }
        auth.grant([.capture, .input, .install], configuration: config)
        let owner = auth.paneID.uuidString
        let recordings = SimulatorRecordings.shared
        let id = UUID().uuidString
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        // Reserve only. No device discovery or recorder is started.
        let entry = try recordings.reserve(id, owner: owner, destination: destination)
        defer { recordings.abandonStartup(entry, id: id) }
        let deadline = try #require(auth.deadline)
        let access = SimulatorRecordings.CaptureAccess(until: deadline)
        entry.access = access
        #expect(recordings.state(id, owner: owner) == "starting")
        #expect(!entry.stopRequested && entry.access?.isRevoked == false)

        switch withdrawal {
        case .reset:
            auth.reset()
            #expect(auth.paneID.uuidString != owner)
            #expect(recordings.state(id, owner: auth.paneID.uuidString) == "busy")
        case .disableCLI:
            config.simulatorCLI = false
            auth.restrict(to: config)
            config.simulatorCLI = true
            auth.restrict(to: config)
            #expect(auth.paneID.uuidString == owner)
        }
        #expect(entry.stopRequested && entry.access?.isRevoked == true)
        #expect(auth.active().isEmpty && auth.deadline == nil)
        let permissions = auth.effective(config)
        for action in [CortaIPCAction.simInspect, .simScreenshot, .simRecord, .simWait, .simFind, .simAssert] {
            #expect(!CortaIPCRouter.allows(action, CortaIPCParams(), configuration: permissions))
        }

        auth.grant([.capture], configuration: config)
        #expect(CortaIPCRouter.allows(.simRecord, CortaIPCParams(), configuration: auth.effective(config)))
        #expect(entry.stopRequested && entry.access?.isRevoked == true)
        access.observe(identity: "late", bytes: 4096)
        #expect(access.confirmedBytes == 0 && access.identity == nil)
        #expect(recordings.output(id, owner: auth.paneID.uuidString) == nil)
    }
}
