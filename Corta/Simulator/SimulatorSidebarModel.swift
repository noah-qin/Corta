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
import SwiftUI

/// Observable state backing the shared iOS and Android simulator sidebar.
@MainActor
@Observable
final class SimulatorSidebarModel {
    var canvasColor = PaneSurfaceView.canvasColor
    var availableDevices: [CortaIPCDevice] = []
    // After refresh, the explicit selection also represents “no target”.
    // The first row may be stale or belong to a different platform.
    var hasLoadedInventory = false
    @ObservationIgnored var pendingInventorySelection: (udid: String, epoch: UInt64)?
    var selectedDeviceUDID: String?
    let windowID = UUID()
    private(set) var selectionEpoch: UInt64 = 0
    // Closing a sidebar can leave its device selected. Expire UI work
    // independently of the selection epoch exposed to IPC.
    private var session = UUID()
    private var observedAndroidSerial: String?

    func matchesSelectionEpoch(_ expected: UInt64) -> Bool {
        guard selectionEpoch == expected else { return false }
        // Discovery may replace an AVD before this sidebar reconciles its row.
        return observedAndroidSerial == device.flatMap { AndroidEmulatorManager.cachedSerial(for: $0.udid) }
    }

    func invalidateActions() {
        session = UUID()
        androidRotationPolicy = nil
        rotationPolicyVersion &+= 1
        textRequest = nil
        if actionIssue != nil || textFailureTarget != nil { hidError = nil }
        toastMessage = nil
        isShowingApps = false
        invalidateInspector()
    }

    func invalidateInspector() {
        isShowingInspector = false
        inspector.invalidate()
        isSlowAnimationsEnabled = false
    }

    var actionTarget: SimulatorActionTarget? {
        guard let device, isActiveBooted else { return nil }
        let serial = isAndroid ? AndroidEmulatorManager.cachedSerial(for: device.udid) : nil
        return SimulatorActionTarget(udid: device.udid, platform: device.platform,
                                     epoch: selectionEpoch, session: session, androidSerial: serial)
    }

    var device: CortaIPCDevice? {
        didSet {
            let serial = device.flatMap { AndroidEmulatorManager.cachedSerial(for: $0.udid) }
            if oldValue?.udid != device?.udid || oldValue?.platform != device?.platform
                || (oldValue?.state == "Booted" && device?.state != "Booted")
                || observedAndroidSerial != serial
            {
                selectionEpoch &+= 1
                nativePreviewUnavailable = false
                invalidateActions()
            }
            observedAndroidSerial = serial
            if oldValue?.udid != device?.udid {
                SimulatorLifecycleTracker.shared.attach(device?.udid, window: windowID)
                nativeDisplayID = nil
                activeIOSPanel = nil
                nativePose = nil
            }
            // A device change can race the asynchronous profile lookup.
            // Drop the previous panel's mask before its replacement draws.
            if let oldValue, oldValue.udid != device?.udid,
                oldValue.platform == "android" || isAndroid || chromeProfile.displays.count > 1
            {
                chromeProfile = .defaultPhone
                androidDisplay = AndroidEmulatorMessages.Display()
                androidTurnDegrees = 0
                androidPosture = nil
                androidGeometry = nil
            }
        }
    }
    var bundleId: String?
    var previewImage: NSImage?
    // Only one of these owns the display. DeviceKit starts before the first
    // IOSurface and handles its own frame callbacks and hit testing.
    var nativeDisplayID: String? {
        didSet {
            guard oldValue != nativeDisplayID else { return }
            nativeCanvasReady = false
            nativePoseInput = nil
            nativeSession = UUID()
            nativePose = nil
        }
    }
    var nativeCanvasReady = false
    private(set) var nativeSession = UUID()
    // nil until the native vendor barrier returns. A missing capability
    // falls back to the controller's verified absolute hinge commands.
    var nativePoseInput: Bool?
    var nativeControlsReady: Bool { nativeCanvasReady && nativePoseInput != nil }
    var wantsNativeDisplay: Bool { !isAndroid && (frameStyle == .native || usesNativeDuo) }
    // Keep the same single-screen DeviceKit view mounted while its replacement
    // confirms the route. The departing view must no longer accept gestures.
    var isLeavingNativeDisplay: Bool { nativeDisplayID != nil && !wantsNativeDisplay }
    var isPresenting: Bool { nativeDisplayID != nil || hasLiveStream }
    var hasLiveStream = false
    var isPolling = false
    private var chosenFrameStyle: SimulatorFrameStyle?
    private var foldableStyle = SimulatorFrameStyle.device
    private var nativePhone = false
    // A failed DeviceKit load affects this selection, not the user's frame preferences.
    private var nativePreviewUnavailable = false

    func nativePreviewDidFail(udid: String, session: UUID) {
        guard device?.udid == udid, nativeSession == session, wantsNativeDisplay else { return }
        nativePreviewUnavailable = true
        onChangePreviewStyle?()
        onShowToast?(L10n.text("simulator.preview.nativeUnavailable"))
    }

    var activeIOSPanel: SimulatorIntegratedPanel?
    var onNativePoseSettled: (() -> Void)?
    var nativePose: SimulatorNativePose? {
        didSet { if oldValue != nativePose { nativePoseRevision &+= 1 } }
    }
    @ObservationIgnored private(set) var nativePoseRevision: UInt64 = 0
    var onChangePreviewStyle: (() -> Void)?
    var frameStyle: SimulatorFrameStyle {
        get {
            if nativePreviewUnavailable { return .screen }
            if isDualScreenIOS { return foldableStyle }
            if !isAndroid, nativePhone { return .native }
            return chosenFrameStyle ?? (isAndroid ? .device : .compact)
        }
        set {
            let retry = nativePreviewUnavailable
            nativePreviewUnavailable = false
            if isDualScreenIOS {
                guard retry || newValue != foldableStyle else { return }
                foldableStyle = newValue
                onChangePreviewStyle?()
                return
            }
            if !isAndroid { nativePhone = newValue == .native }
            if newValue != .native { chosenFrameStyle = newValue }
            if !isAndroid { onChangePreviewStyle?() }
        }
    }
    var zoom: CGFloat = 1
    var isShowingTextInput = false
    var onText: ((String) -> Void)?
    var onRetryStream: (() -> Void)?
    var liveSurfaceSize: CGSize = .zero
    var transitionOverlay: SimulatorStageTransitionState?
    var showsWaitingPlaceholder = false
    var chromeProfile: SimulatorDeviceChromeProfile = .defaultPhone
    var orientation: SimctlManager.PhysicalOrientation = .portrait
    var rotationDegrees: Double = 0
    // Updated only with the first delivered image at a new Android rotation.
    var androidTurnDegrees: Double = 0
    var portraitTargetWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    var landscapeTargetWidth: CGFloat = SimulatorSidebarViewController.defaultLandscapeWidth
    var isBooting = false {
        didSet {
            if isBooting && !oldValue { invalidateActions() }
        }
    }
    var isLoadingDevices = false
    var isRecording = false
    var recordings: any SimulatorSidebarRecorder = SimulatorRecordings.shared
    var recordingOwner = "ui:" + UUID().uuidString
    var recordingRequest: SimulatorRecordingAction?
    var recordingSessions: [String: UUID] = [:]
    var recordingRecovery: [String: SimulatorIssue] = [:]
    var recordingRevision: UInt64 = 0

    // Finalizing or recovering an existing file does not require a booted device.
    var recordingTarget: SimulatorActionTarget? {
        guard let device else { return nil }
        return SimulatorActionTarget(udid: device.udid, platform: device.platform,
                                     epoch: selectionEpoch, session: session, androidSerial: nil)
    }

    var isChangingHinge = false {
        didSet {
            guard oldValue != isChangingHinge else { return }
            pendingHingeAction = isChangingHinge ? hingeAction : nil
        }
    }
    private(set) var pendingHingeAction: SimulatorHingeAction?
    var androidGeometry: AndroidDisplayGeometry?
    var androidDisplay = AndroidEmulatorMessages.Display()
    var androidPosture: AndroidEmulatorMessages.Posture?
    var hasAndroidHinge: Bool {
        guard isAndroid, let id = device?.udid else { return false }
        return AndroidEmulatorManager.metadata(for: id)?.hasHinge == true
    }
    var isCapturingKeyboard = false
    var androidRotationPolicy: AndroidRotationPolicy?
    var rotationPolicyVersion: UInt64 = 0
    var isSlowAnimationsEnabled = false
    let inspector = SimulatorInspectorSession()
    var isShowingDevicePicker = false
    var isShowingInspector = false {
        didSet {
            if oldValue && !isShowingInspector { inspector.close() }
        }
    }
    var isShowingApps = false
    var lastError: String?
    @ObservationIgnored private var textRequest: UUID?
    @ObservationIgnored private var textFailureTarget: SimulatorActionTarget?
    var hidError: String? {
        didSet {
            actionIssue = nil
            textRequest = nil
            textFailureTarget = nil
        }
    }
    private(set) var actionIssue: SimulatorIssue?

    func showIssue(_ issue: SimulatorIssue) {
        hidError = issue.summary
        actionIssue = issue
    }

    func refreshMissingFolder(_ issue: SimulatorIssue) {
        guard !isLoadingDevices, let onRefreshDevices,
            issue.context == .deviceFolder, actionIssue?.context == .deviceFolder,
            actionIssue?.details == issue.details, actionIssue?.summary == issue.summary else { return }
        hidError = nil
        onRefreshDevices()
    }

    var toastMessage: String?

    var onSelectDevice: ((CortaIPCDevice) -> Void)?
    var onBootSelectedDevice: (() -> Void)?
    var onRefreshDevices: (() -> Void)?
    var onCreateDevice: (() -> Void)?
    var onRestartDevice: (() -> Void)?
    var onEraseDevice: (() -> Void)?
    var onShowInFinder: (() -> Void)?
    var onDeleteSelectedDevice: (() -> Void)?
    var onToggleKeyboardCapture: (() -> Void)?
    var onToggleSlowAnimations: ((Bool) -> Void)?
    var onDropAppBundle: ((URL, SimulatorActionTarget) -> Void)?
    var onShowToast: ((String) -> Void)?
    var onCaptureScreenshot: (() -> Void)?
    var onToggleRecording: (() -> Void)?
    var onToggleHinge: (() -> Void)?
    var onRotate: ((SimctlManager.RotationDirection) -> Void)?
    var onPressHome: (() -> Void)?
    var onPressBack: (() -> Void)?
    var onPressRecents: (() -> Void)?
    var onPressHIDButton: ((UInt32, UInt32) -> Void)?
    var onSetHIDButton: ((UInt32, UInt32, Bool) -> Void)?
    var onTouch: ((CGPoint, SimulatorHIDBridge.TouchPhase) -> Void)?
    var onAndroidKey: ((AndroidEmulatorManager.HardwareKey, AndroidEmulatorMessages.KeyAction) -> Void)?
    var onAndroidDisplaySize: ((CGSize) -> Void)?
    var onShutdownDevice: (() -> Void)?
    var onClose: ((Bool) -> Void)?

    var isAndroid: Bool {
        device?.platform == "android"
    }

    var selectedDevice: CortaIPCDevice? {
        if hasLoadedInventory { return device }
        if let selectedDeviceUDID,
            let match = availableDevices.first(where: { $0.udid == selectedDeviceUDID })
        {
            return match
        }
        return device ?? availableDevices.first
    }

    var isActiveBooted: Bool {
        device?.state == "Booted" && !isBooting
    }
}

extension SimulatorSidebarModel {
    // Only a retry of the same action can dismiss its notice. Other actions
    // may post the same message while the text is in flight.
    func beginTextInput(for target: SimulatorActionTarget) -> @MainActor (String?) -> Void {
        let request = UUID()
        textRequest = request
        return { [weak self] error in
            guard let self, self.textRequest == request, self.actionTarget == target else { return }
            self.textRequest = nil
            if let error {
                self.hidError = error
                self.textFailureTarget = target
            } else if self.textFailureTarget == target {
                self.hidError = nil
            }
        }
    }
}

nonisolated struct SimulatorActionTarget: Hashable, Sendable {
    let udid: String
    let platform: String
    let epoch: UInt64
    let session: UUID
    let androidSerial: String?

    var isAndroid: Bool { platform == "android" }

    @MainActor
    func install(_ url: URL, isCurrent: @MainActor () -> Bool) async throws -> String {
        if isAndroid {
            let serial = try await confirmedAppSerial(isCurrent: isCurrent)
            return try await AndroidEmulatorManager.installAndLaunch(
                udid: udid, apkPath: url.path, packageName: nil, expectedSerial: serial)
        }
        return try await SimctlManager.installAndLaunch(udid: udid, appPath: url.path, bundleId: nil)
    }

    // An AVD keeps the same UDID across launches. Its adb port can move or
    // be reused by a different AVD while the drop provider or alert is open.
    @MainActor
    func confirmedAppSerial(
        isCurrent: @MainActor () -> Bool,
        probe: @Sendable (String) async throws -> String = AndroidEmulatorManager.runningAVDName
    ) async throws -> String {
        guard let androidSerial, let name = AndroidEmulatorManager.avdName(from: udid),
            isCurrent(), try await probe(androidSerial) == name,
            !Task.isCancelled, isCurrent(), AndroidEmulatorManager.cachedSerial(for: udid) == androidSerial
        else { throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "The selected emulator changed.") }
        return androidSerial
    }
}
