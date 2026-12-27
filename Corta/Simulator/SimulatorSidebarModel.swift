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
    var selectedDeviceUDID: String?
    var device: CortaIPCDevice? {
        didSet {
            if oldValue?.udid != device?.udid {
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
                androidPosture = nil
            }
        }
    }
    var bundleId: String?
    var previewImage: NSImage?
    var hasLiveStream = false
    var isPolling = false
    private var chosenFrameStyle: SimulatorFrameStyle?
    private var foldableStyle = SimulatorFrameStyle.device
    private var nativePhone = false
    var activeIOSPanel: SimulatorIntegratedPanel?
    var nativePose: SimulatorNativePose?
    var onChangePreviewStyle: ((SimulatorIntegratedPanel) -> Void)?
    var frameStyle: SimulatorFrameStyle {
        get {
            if isDualScreenIOS { return foldableStyle }
            if !isAndroid, nativePhone { return .native }
            return chosenFrameStyle ?? (isAndroid ? .device : .compact)
        }
        set {
            if isDualScreenIOS {
                guard newValue != foldableStyle else { return }
                foldableStyle = newValue
                if let activeIOSPanel { onChangePreviewStyle?(activeIOSPanel) }
                return
            }
            if !isAndroid { nativePhone = newValue == .native }
            if newValue != .native { chosenFrameStyle = newValue }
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
    var portraitTargetWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    var landscapeTargetWidth: CGFloat = SimulatorSidebarViewController.defaultLandscapeWidth
    var isBooting = false
    var isLoadingDevices = false
    var isRecording = false
    var isChangingHinge = false {
        didSet {
            guard oldValue != isChangingHinge else { return }
            pendingHingeAction = isChangingHinge ? hingeAction : nil
        }
    }
    private(set) var pendingHingeAction: SimulatorHingeAction?
    var androidDisplay = AndroidEmulatorMessages.Display()
    var androidPosture: AndroidEmulatorMessages.Posture?
    var hasAndroidHinge: Bool {
        guard isAndroid, let id = device?.udid else { return false }
        return AndroidEmulatorManager.metadata(for: id)?.hasHinge == true
    }
    var isCapturingKeyboard = false
    var isSlowAnimationsEnabled = false
    var activeLocationID: String = "none"
    var customLocationText: String = ""
    var isShowingDevicePicker = false
    var isShowingInspector = false
    var isShowingApps = false
    var lastError: String?
    var hidError: String?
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
    var onDropAppBundle: ((URL) -> Void)?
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
