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
struct SimulatorRecordingRecoveryTests {
    private let recordings = SimulatorRecordings()
    private let owner = "ui:fixture"
    private let device = "android:Fixture"
    private let destination = URL(fileURLWithPath: "/fixture/video.mp4")

    @Test func onlyCurrentFailureCanReleaseItsSlotAndKeepsRecoveryFiles() throws {
        let entry = try recordings.reserve(device, owner: owner, destination: destination)
        let folder = entry.local.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("recovery".utf8).write(to: entry.local)
        let model = SimulatorSidebarModel()
        model.recordings = recordings
        model.recordingOwner = owner
        let selected = CortaIPCDevice(udid: device, name: "Fixture", runtime: "37", state: "Booted")
        model.device = selected
        model.recordingSessions[device] = UUID()
        let failure = CortaIPCError(code: "RECORD_EXPORT_FAILED", message: entry.local.path)
        entry.state = "saving"
        recordings.complete(entry, id: device, failure: failure)
        let previous = try #require(model.recordingRetryID)
        #expect(!recordings.cancelRetry(device, owner: "ui:other", id: previous))
        entry.state = "saving"
        #expect(!model.cancelRecordingRetry(previous))
        recordings.complete(entry, id: device, failure: failure)
        let current = try #require(model.recordingRetryID)
        #expect(!model.cancelRecordingRetry(previous))
        model.device = nil
        #expect(!model.cancelRecordingRetry(current))
        model.device = selected
        let issue = SimulatorIssue(failure, context: .record)
        model.recordingRecovery[device] = issue
        model.showIssue(issue)
        #expect(model.cancelRecordingRetry(current))
        #expect(model.actionIssue == nil && model.recordingRecovery.isEmpty)
        #expect(model.recordingSessions.isEmpty && model.recordingAction == .start)
        let next = try recordings.reserve(device, owner: owner, destination: destination)
        defer { recordings.abandonStartup(next, id: device) }
        #expect(!model.cancelRecordingRetry(current))
        #expect(try Data(contentsOf: entry.local) == Data("recovery".utf8))
    }
}
