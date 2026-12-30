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

import AppKit
import CortaIPC
import Foundation
import Testing

@testable import Corta

@MainActor
private final class SidebarRecorderStub: SimulatorSidebarRecorder {
    var device: String?
    var pane: String?
    var status = "idle"
    var completion: ((Result<URL, Error>) -> Void)?
    var starts = 0
    var finishes: [Bool] = []
    var stops: [String?] = []
    var succeeds = false
    let file = URL(fileURLWithPath: "/fixture/capture.mp4")

    func state(_ udid: String, owner: String) -> String {
        guard device == udid else { return "idle" }
        return owner == pane ? status : "busy"
    }

    func start(
        _ udid: String, owner: String, out: String?, completion: ((Result<URL, Error>) -> Void)?
    ) async throws {
        starts += 1
        let path = try #require(out)
        #expect(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("Corta-Simulator-Twin-"))
        #expect(URL(fileURLWithPath: path).pathExtension == "mp4")
        device = udid
        pane = owner
        status = "recording"
        self.completion = completion
    }

    func finish(_ udid: String, owner: String, retry: Bool, out: String?) async throws -> URL {
        finishes.append(retry)
        #expect(out == nil)
        #expect(state(udid, owner: owner) == (retry ? "failed" : "recording"))
        if succeeds {
            status = "saved"
            completion?(.success(file))
            return file
        }
        throw failExport()
    }

    func failExport() -> CortaIPCError {
        status = "failed"
        let error = CortaIPCError(code: "RECORD_EXPORT_FAILED", message: "Recovery location: " + file.path)
        completion?(.failure(error))
        return error
    }

    func stopAll(pane: String?, includeSidebar: Bool) {
        stops.append(pane)
        #expect(!includeSidebar)
        if pane == self.pane, status == "recording" { status = "saving" }
    }
}

@MainActor
struct SimulatorRecordingActionTests {
    private let first = CortaIPCDevice(udid: "A", name: "Twin", runtime: "27", state: "Booted")
    private let second = CortaIPCDevice(udid: "B", name: "Twin", runtime: "27", state: "Booted")
    private let sidebar = SimulatorSidebarViewController()
    private let recorder = SidebarRecorderStub()
    private var model: SimulatorSidebarModel { sidebar.model }

    private func start() async {
        model.device = first
        model.recordings = recorder
        #expect(model.recordingAction == .start)
        sidebar.toggleRecording()
        #expect(model.recordingAction == .busy)
        sidebar.toggleRecording()
        await sidebar.recordingTask?.value
        #expect(recorder.starts == 1)
        #expect(model.recordingAction == .stop)
        #expect(model.recordingBlocksPose)
    }

    @Test func failedExportRetriesOriginalWithoutStartingAgain() async {
        await start()
        model.isChangingHinge = true
        for retry in [false, true] {
            sidebar.toggleRecording()
            #expect(model.recordingAction == .saving)
            sidebar.toggleRecording()
            await sidebar.recordingTask?.value
            #expect(recorder.finishes.last == retry)
            #expect(model.recordingAction == .retry)
            #expect(model.recordingAction.symbol != SimulatorRecordingAction.start.symbol)
            #expect(model.recordingAction.help == L10n.text("simulator.sidebar.recordRetry"))
            #expect(model.recordingHelp.contains(recorder.file.path))
            #expect(model.actionIssue?.details?.contains(recorder.file.path) == true)
        }
        recorder.succeeds = true
        sidebar.toggleRecording()
        await sidebar.recordingTask?.value
        #expect(recorder.finishes == [false, true, true])
        #expect(recorder.starts == 1)
        #expect(model.recordingRecovery.isEmpty)
        #expect(model.actionIssue == nil)
        #expect(model.toastMessage == L10n.text("simulator.sidebar.recordingSaved"))
        #expect(model.recordingAction == .busy)
        model.isChangingHinge = false
        #expect(model.recordingAction == .start)
    }

    @Test(arguments: [true, false])
    func lateFailureSurvivesCloseOrSwitchWithoutUpdatingNewSelection(close: Bool) async {
        await start()
        let target = model.recordingTarget
        if close { model.invalidateActions() }
        sidebar.stopActiveRecordingIfNeeded()
        if !close { model.device = second }
        #expect(model.recordingTarget != target)
        #expect(recorder.stops == [sidebar.recordingOwner])
        #expect(model.recordingAction == (close ? .saving : .start))
        _ = recorder.failExport()
        #expect(model.actionIssue == nil)
        #expect(model.toastMessage == nil)
        if !close { #expect(!model.recordingHelp.contains(recorder.file.path)) }

        let other = SimulatorSidebarViewController()
        other.model.device = first
        other.model.recordings = recorder
        #expect(other.model.recordingAction == .busy)
        #expect(!other.model.canShutdownDevice)
        other.toggleRecording()
        #expect(recorder.finishes.isEmpty)
        #expect(!other.model.recordingHelp.contains(recorder.file.path))

        model.device = first
        #expect(model.canShutdownDevice)
        model.device?.state = "Shutdown"
        #expect(!model.canShutdownDevice)
        #expect(model.showsRecordingControl)
        #expect(model.recordingAction == .retry)
        #expect(model.recordingHelp.contains(recorder.file.path))
        recorder.succeeds = true
        sidebar.toggleRecording()
        await sidebar.recordingTask?.value
        #expect(recorder.finishes == [true])
        #expect(recorder.starts == 1)
        #expect(model.toastMessage != nil)
        #expect(!model.showsRecordingControl)
    }

    @Test func staleIntentNeverActsOnANewDeviceOrStartsAfterAutomaticStop() async {
        model.device = first
        model.recordings = recorder
        sidebar.toggleRecording()
        model.device = second
        await sidebar.recordingTask?.value
        #expect(recorder.starts == 0)
        await start()
        sidebar.toggleRecording()
        recorder.status = "saving"
        await sidebar.recordingTask?.value
        #expect(model.recordingAction == .saving)
        sidebar.toggleRecording()
        #expect(recorder.finishes.isEmpty)
        _ = recorder.failExport()
        #expect(model.recordingAction == .retry)
        #expect(model.actionIssue?.details?.contains(recorder.file.path) == true)
    }
}
