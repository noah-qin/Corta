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
import IOSurface
import Testing

@testable import Corta

extension SimulatorMotionTests {
    @MainActor @Test func duoKeepsTheMountedPreviewAcrossASurfaceGap() throws {
        let sidebar = SimulatorSidebarViewController()
        defer { sidebar.stop() }
        let model = sidebar.model
        let id = UUID().uuidString
        model.device = CortaIPCDevice(udid: id, name: "Duo", runtime: "iOS", state: "Booted")
        var cover = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        cover.integratedIDs = [1, 2]
        model.activeIOSPanel = cover
        model.frameStyle = .screen
        sidebar.screenStream = SimulatorScreenStream(
            udid: id, initial: cover, onSurfaceUpdate: { _, _ in },
            onFrame: {}, onOrientationChange: { _ in }, onFailure: { _ in })
        let size = CGSize(width: 900, height: 1800)
        sidebar.reportSurface(true, size: size)
        sidebar.reportSurface(false, size: .zero)
        #expect(model.hasLiveStream)
        #expect(model.liveSurfaceSize == size)
        let interrupted = try #require(sidebar.firstFrameTask)
        #expect(!interrupted.isCancelled)
        // The timeout can expire behind another window. A repeated nil surface
        // is coalesced, so resuming must restore the timeout without a callback.
        interrupted.cancel()
        sidebar.resumeIOSStream()
        let recovery = try #require(sidebar.firstFrameTask)
        #expect(recovery != interrupted)
        #expect(!recovery.isCancelled)
        let inside = CGSize(width: 1800, height: 2100)
        let surface = try #require(IOSurface(properties: [.width: 8, .height: 8, .bytesPerElement: 4]))
        sidebar.liveDisplayController.update(surface: surface)
        sidebar.reportSurface(true, size: inside)
        #expect(model.hasLiveStream && model.liveSurfaceSize == inside)
        #expect(recovery.isCancelled)
        sidebar.resumeIOSStream()
        #expect(sidebar.firstFrameTask == recovery)
        sidebar.stopLiveStream()
        #expect(!model.hasLiveStream && model.liveSurfaceSize == .zero)
    }

    @MainActor @Test func singleScreenGapKeepsTheStartupCheckAndClearsLiveState() {
        let sidebar = SimulatorSidebarViewController()
        defer { sidebar.stop() }
        var phone = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        phone.integratedIDs = [1]
        sidebar.model.activeIOSPanel = phone
        let startup = Task<Void, Never> { try? await Task.sleep(for: .seconds(4)) }
        sidebar.firstFrameTask = startup
        let size = CGSize(width: 1260, height: 2736)
        sidebar.reportSurface(false, size: .zero)
        #expect(!sidebar.model.hasLiveStream && !startup.isCancelled)
        sidebar.reportSurface(true, size: size)
        #expect(startup.isCancelled)
        #expect(sidebar.model.hasLiveStream && sidebar.model.liveSurfaceSize == size)
    }

    @MainActor @Test func switchingFromDuoToAirRetiresTheNativeCanvas() {
        let model = SimulatorSidebarModel()
        defer { model.device = nil }
        let duo = CortaIPCDevice(udid: "A", name: "Duo", runtime: "iOS", state: "Booted")
        model.device = duo
        model.nativeDisplayID = duo.udid
        model.nativeCanvasReady = true
        model.nativePoseInput = true
        model.activeIOSPanel = SimulatorIntegratedPanel(id: 2, type: 0, orientation: 3, lit: true)
        let session = model.nativeSession
        #expect(model.nativeControlsReady && model.isPresenting)
        model.device = CortaIPCDevice(udid: "B", name: "Air", runtime: "iOS", state: "Booted")
        #expect(model.nativeSession != session)
        #expect(model.activeIOSPanel == nil && model.nativeDisplayID == nil)
        #expect(!model.nativeCanvasReady && model.nativePoseInput == nil)
        #expect(!model.isPresenting && !model.nativeControlsReady)
    }

    @MainActor @Test func duoTouchWaitsForTheConfirmedPanelToPresent() {
        let sidebar = SimulatorSidebarViewController()
        defer { sidebar.stop() }
        var inner = SimulatorIntegratedPanel(id: 2, type: 0, orientation: 3, lit: true)
        inner.integratedIDs = [1, 2]
        sidebar.model.activeIOSPanel = inner
        #expect(sidebar.touchPanel(confirmed: inner, presentedID: nil) == nil)
        sidebar.model.hasLiveStream = true
        #expect(sidebar.touchPanel(confirmed: nil, presentedID: 2) == nil)
        #expect(sidebar.touchPanel(confirmed: inner, presentedID: 1) == nil)
        #expect(sidebar.touchPanel(confirmed: inner, presentedID: nil) == nil)
        #expect(sidebar.touchPanel(confirmed: inner, presentedID: 2) == inner)
        sidebar.model.isChangingHinge = true
        #expect(sidebar.touchPanel(confirmed: inner, presentedID: 2) == nil)
    }
}

/// No device connection or display. Supply the same startup, gap and
/// cancellation callbacks the controller receives from a real subscription.
@MainActor
struct SimulatorPreviewHandoffTests {
    @Test func aQueuedReportCannotOutliveAGapAndAnIdenticalReplacement() throws {
        let reports = SimulatorSurfaceReports()
        #expect(reports.update(hasSurface: false, size: .zero) == nil)
        let first = try #require(reports.update(hasSurface: true, size: size))
        #expect(reports.update(hasSurface: true, size: size) == nil)
        #expect(reports.isCurrent(first))
        let gap = try #require(reports.update(hasSurface: false, size: .zero))
        let replacement = try #require(reports.update(hasSurface: true, size: size))
        #expect(!reports.isCurrent(first))
        #expect(!reports.isCurrent(gap))
        #expect(reports.isCurrent(replacement))
    }

    private let id = UUID().uuidString
    private let size = CGSize(width: 1260, height: 2736)

    @Test(arguments: [false, true])
    func failedNativePreviewOnlyOverridesTheCurrentSelection(dual: Bool) {
        let model = SimulatorSidebarModel()
        defer { model.device = nil }
        let phone = CortaIPCDevice(udid: id, name: "Phone", runtime: "iOS", state: "Booted")
        let android = CortaIPCDevice(
            udid: "android:" + UUID().uuidString, name: "Test", runtime: "35", state: "Booted", platform: "android")
        var panel = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        panel.integratedIDs = dual ? [1, 2] : [1]
        let requested: SimulatorFrameStyle = dual ? .device : .native
        model.device = android
        model.frameStyle = .compact
        model.device = phone
        model.activeIOSPanel = panel
        model.frameStyle = requested
        model.nativeDisplayID = id
        let session = model.nativeSession
        var changes = 0
        var messages: [String] = []
        model.onChangePreviewStyle = { changes += 1 }
        model.onShowToast = { messages.append($0) }
        model.nativePreviewDidFail(udid: id, session: session)
        model.nativePreviewDidFail(udid: id, session: session)
        #expect(model.frameStyle == .screen)
        #expect(!model.wantsNativeDisplay)
        #expect(changes == 1)
        #expect(messages == [L10n.text("simulator.preview.nativeUnavailable")])

        model.frameStyle = requested
        #expect(model.wantsNativeDisplay)
        #expect(changes == 2)
        model.nativePreviewDidFail(udid: id, session: session)
        model.device = android
        #expect(model.frameStyle == .compact)
        model.device = phone
        model.activeIOSPanel = panel
        model.nativeDisplayID = id
        model.nativePreviewDidFail(udid: id, session: session)
        #expect(model.frameStyle == requested)
        model.frameStyle = .compact
        model.nativePreviewDidFail(udid: id, session: model.nativeSession)
        #expect(model.frameStyle == .compact)
        #expect(messages.count == 2)
    }

    private func nativePhone() -> SimulatorSidebarViewController {
        let sidebar = SimulatorSidebarViewController()
        let model = sidebar.model
        model.device = CortaIPCDevice(udid: id, name: "Air", runtime: "iOS", state: "Booted")
        var panel = SimulatorIntegratedPanel(id: 1, type: 0, orientation: 1, lit: true)
        panel.integratedIDs = [1]
        model.activeIOSPanel = panel
        model.frameStyle = .native
        model.nativeDisplayID = id
        return sidebar
    }

    private func beginHandoff(_ sidebar: SimulatorSidebarViewController) {
        sidebar.model.frameStyle = .compact
        sidebar.prepareIOSPipeline(for: id)
        sidebar.screenStream = SimulatorScreenStream(
            udid: id, initial: sidebar.model.activeIOSPanel, onSurfaceUpdate: { _, _ in },
            onFrame: {}, onOrientationChange: { _ in }, onFailure: { _ in })
    }

    @Test func aDelayedFirstSurfaceKeepsTheSameCanvasWithoutInput() throws {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        let model = sidebar.model
        let session = model.nativeSession
        let panel = try #require(model.activeIOSPanel)
        model.previewImage = NSImage(size: size)
        beginHandoff(sidebar)
        sidebar.reportSurface(false, size: .zero)
        #expect(model.nativeSession == session && model.nativeDisplayID == id)
        #expect(model.isPresenting && !model.hasLiveStream && model.previewImage == nil)
        #expect(model.isLeavingNativeDisplay && !model.deviceControls.allows(.input))
        #expect(sidebar.touchPanel(confirmed: panel, presentedID: nil) == nil)
        sidebar.reportSurface(true, size: size)
        #expect(model.nativeSession != session && model.nativeDisplayID == nil)
        #expect(model.hasLiveStream && model.liveSurfaceSize == size)
        #expect(model.deviceControls.allows(.input))
        #expect(sidebar.touchPanel(confirmed: panel, presentedID: nil) == panel)
    }

    @Test func returningToNativeCancelsThePendingStream() {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        let session = sidebar.model.nativeSession
        beginHandoff(sidebar)
        let epoch = sidebar.streamEpoch
        sidebar.model.frameStyle = .native
        sidebar.prepareIOSPipeline(for: id)
        #expect(sidebar.streamEpoch != epoch && sidebar.screenStream == nil)
        #expect(sidebar.model.nativeSession == session && sidebar.model.nativeDisplayID == id)
        #expect(!sidebar.model.isLeavingNativeDisplay)
    }

    @Test func closingOrChangingDevicesRetiresTheDepartingView() {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        beginHandoff(sidebar)
        sidebar.model.device = CortaIPCDevice(udid: "B", name: "Air", runtime: "iOS", state: "Booted")
        #expect(sidebar.model.nativeDisplayID == nil && !sidebar.model.isPresenting)
        let closing = nativePhone()
        beginHandoff(closing)
        closing.stop()
        #expect(closing.model.nativeDisplayID == nil && closing.screenStream == nil)
    }

    @Test func startupTimeoutReleasesTheViewAndALateSurfaceCanStillArrive() {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        beginHandoff(sidebar)
        let epoch = sidebar.streamEpoch
        sidebar.finishWaitingForSurface()
        #expect(!sidebar.model.isPresenting && sidebar.model.nativeDisplayID == nil)
        #expect(sidebar.streamEpoch == epoch && sidebar.screenStream != nil)
        sidebar.reportSurface(true, size: size)
        #expect(sidebar.model.hasLiveStream && sidebar.model.isPresenting)
    }

    @Test func aSuspendedSubscriptionCannotSupplyAFirstFrameOrTouchOnWake() throws {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        beginHandoff(sidebar)
        let renderer = sidebar.liveDisplayController.renderer
        let previous = renderer.beginSession()
        let surface = try #require(IOSurface(properties: [.width: 8, .height: 8, .bytesPerElement: 4]))
        renderer.update(surface: surface, session: previous)
        sidebar.reportSurface(true, size: size)
        #expect(renderer.hasSurface)
        let original = sidebar.streamEpoch
        sidebar.suspendSources()
        #expect(sidebar.streamEpoch != original && sidebar.screenStream == nil)
        #expect(sidebar.model.hasLiveStream && !renderer.hasSurface)
        renderer.update(surface: surface, session: previous)
        #expect(!renderer.hasSurface)
        let stream = SimulatorScreenStream(
            udid: id, initial: sidebar.model.activeIOSPanel, onSurfaceUpdate: { _, _ in },
            onFrame: {}, onOrientationChange: { _ in }, onFailure: { _ in })
        sidebar.screenStream = stream
        sidebar.resumeIOSStream()
        let wake = try #require(sidebar.firstFrameTask)
        #expect(!wake.isCancelled && stream.confirmedPanel == nil)
        #expect(sidebar.touchPanel(confirmed: stream.confirmedPanel, presentedID: nil) == nil)
        sidebar.reportSurface(true, size: size)
        #expect(wake.isCancelled)
    }

    @Test func aSingleScreenGapAndWakeBothRearmRecovery() throws {
        let sidebar = nativePhone()
        defer { sidebar.stop() }
        beginHandoff(sidebar)
        sidebar.reportSurface(true, size: size)
        let oldInput = sidebar.inputSession
        sidebar.reportSurface(false, size: .zero)
        let gap = try #require(sidebar.firstFrameTask)
        #expect(!gap.isCancelled && !sidebar.model.hasLiveStream && oldInput.isCancelled)
        #expect(sidebar.touchPanel(confirmed: sidebar.model.activeIOSPanel, presentedID: nil) == nil)
        gap.cancel()
        sidebar.resumeIOSStream()
        let wake = try #require(sidebar.firstFrameTask)
        #expect(wake != gap && !wake.isCancelled)
        sidebar.reportSurface(true, size: size)
        #expect(wake.isCancelled && sidebar.model.hasLiveStream)
    }
}
