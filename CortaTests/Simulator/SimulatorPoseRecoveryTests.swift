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
import Testing

@testable import Corta

@MainActor struct SimulatorPoseRecoveryTests {
    @Test func ignoreOtherButtonsGapsAndCancelledDrags() {
        let center = { (column: Int) in CGPoint(x: column, y: 11) }
        #expect(SimulatorPoseRecovery.button(at: center(16)) == nil)
        #expect(SimulatorPoseRecovery.button(at: center(50)) == .closed)
        #expect(SimulatorPoseRecovery.button(at: center(66)) == nil)
        #expect(SimulatorPoseRecovery.button(at: center(84)) == .partial)
        #expect(SimulatorPoseRecovery.button(at: center(118)) == .open)
        #expect(SimulatorPoseRecovery.button(at: CGPoint(x: 42, y: 24)) == nil)
        let model = activeModel()
        #expect(SimulatorPoseRecovery(model: model, start: center(50), end: center(84)) == nil)
        #expect(SimulatorPoseRecovery(model: model, start: center(118), end: center(118)) == nil)
    }

    private func activeModel() -> SimulatorSidebarModel {
        let model = SimulatorSidebarModel()
        model.nativeDisplayID = "unit-duo"
        model.nativeCanvasReady = true
        model.nativePoseInput = true
        model.nativePose = .open
        return model
    }

    @Test func motionRecordingAndReattachmentInvalidateRecovery() throws {
        let model = activeModel()
        let point = CGPoint(x: 50, y: 11)
        let close = try #require(SimulatorPoseRecovery(model: model, start: point, end: point))
        #expect(close.pending(udid: "unit-duo"))
        #expect(!close.pending(udid: "another"))
        model.isRecording = true
        #expect(!close.pending(udid: "unit-duo"))
        model.isRecording = false
        model.nativePose = .partial
        model.nativePose = .open
        #expect(!close.pending(udid: "unit-duo"))
        let next = try #require(SimulatorPoseRecovery(model: model, start: point, end: point))
        model.nativeDisplayID = nil
        model.nativeDisplayID = "unit-duo"
        model.nativeCanvasReady = true
        model.nativePoseInput = true
        model.nativePose = .open
        #expect(!next.pending(udid: "unit-duo"))
    }
}

extension SimulatorMotionTests {
    /// Simulate the missing response by omitting the native button's HID
    /// sequence. The real recovery must move the guest and the live canvas.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["CORTA_TEST_MISSED_FOLD"] != nil))
    func missedFold() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["CORTA_TEST_MISSED_FOLD"])
        let device = try await unfoldedFixture(id)
        let sidebar = SimulatorSidebarViewController()
        let window = Self.window(sidebar)
        defer { sidebar.stop(); window.orderOut(nil) }
        sidebar.show(device: device, bundleId: nil, initialImage: nil, isBooting: false)
        try await waitForCanvas(sidebar, window: window, id: id)
        try #require(sidebar.model.nativePose == .open)
        for target in [SimulatorNativePose.closed, .open] {
            let point = CGPoint(x: target == .closed ? 50 : 118, y: 11)
            let check = try #require(SimulatorPoseRecovery(model: sidebar.model, start: point, end: point))
            SimulatorRecordings.shared.nativeInteraction(id, recovery: check)
            try await Task.sleep(for: .milliseconds(2400))
            let panel = try await SimulatorIntegratedPanel.confirmed(udid: id)
            print("Corta recovery", target, sidebar.model.nativePose as Any, panel.hingeAction as Any)
            #expect(sidebar.model.nativePose == target)
            #expect(panel.hingeAction == (target == .closed ? .unfold : .fold))
            #expect(sidebar.model.hidError == nil)
        }
    }
}
