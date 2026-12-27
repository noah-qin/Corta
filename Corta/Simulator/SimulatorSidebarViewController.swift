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
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// Observable state backing the trailing iOS Simulator floating card sidebar.
@MainActor
@Observable
final class SimulatorSidebarModel {
    var canvasColor = PaneSurfaceView.canvasColor
    var availableDevices: [CortaIPCDevice] = []
    var selectedDeviceUDID: String?
    var device: CortaIPCDevice? {
        didSet {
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
    var isDualScreenIOS: Bool { !isAndroid && chromeProfile.displays.count == 2 }
    var frameStyle: SimulatorFrameStyle {
        get {
            if isDualScreenIOS { return foldableStyle }
            if !isAndroid, nativePhone { return .native }
            return chosenFrameStyle ?? (isAndroid ? .device : .compact)
        }
        set {
            if isDualScreenIOS { foldableStyle = newValue; return }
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

/// Trailing sidebar hosting a minimalist floating card aligned pixel-for-pixel
/// with the adjacent terminal pane (`PaneSurfaceView`).
/// Streams zero-copy `IOSurface` frames directly into a `CAMetalLayer` via an
/// embedded Metal shader (falling back to snapshot polling only if unavailable).
/// Manual screenshots and screen recordings save cleanly to the user's Desktop.
@MainActor
final class SimulatorSidebarViewController: NSViewController {
    static let defaultWidth: CGFloat = 332
    static let defaultLandscapeWidth: CGFloat = 520
    static let refreshInterval: TimeInterval = 1.0

    let model = SimulatorSidebarModel()
    let liveDisplayController = SimulatorLiveDisplayController()
    var onTabletChange: ((Bool) -> Void)?
    var onTargetChange: (() -> Void)?
    var onCloseRequested: ((Bool) -> Void)?
    var onOrientationChanged: ((Bool, Bool) -> Void)?

    var screenStream: SimulatorScreenStream?
    var androidScreenStream: AndroidScreenStream?
    /// Set while a stream is being set up, so a refresh cannot start a second.
    var pendingIOSStreamUDID: String?
    var pendingAndroidStreamUDID: String?
    var knownOrientations: [String: SimctlManager.PhysicalOrientation] = [:]
    private(set) var isPanelOpen = false
    var canStream: Bool {
        isPanelOpen && view.window?.occlusionState.contains(.visible) == true
    }
    var refreshTask: Task<Void, Never>?
    var streamEpoch = UUID()
    var retryTask: Task<Void, Never>?
    var retryCount = 0
    var androidDisplayPixelSize: CGSize = .zero
    var reportedLandscape = false
    private var occlusionObserver: (any NSObjectProtocol)?
    let recordingOwner = "ui:" + UUID().uuidString
    var hingeTask: Task<Void, Never>?
    var recordingTask: Task<Void, Never>?
    var refreshTimer: Timer?
    var captureTask: Task<Void, Never>?
    var bootTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    var waitingPlaceholderTask: Task<Void, Never>?
    var transitionOverlayTask: Task<Void, Never>?
    var pendingIncomingBlurTransition = false
    var queuedIncomingSnapshot: SimulatorStageTransitionSnapshot?
    var isOutgoingBeatFinished = true
    var externalSyncTask: Task<Void, Never>?
    var chromeTask: Task<Void, Never>?
    var deviceSetObserverToken: UInt64?
    var studioWatcher: AndroidStudioSyncWatcher?
    var keyboardEventMonitor: Any?
    var mouseOutsideMonitor: Any?
    var lastModifierFlags: NSEvent.ModifierFlags = []
    var isRegisteringObserver = false
    var pendingRefresh = false
    var isRotatingLocally = false
    var rotationGeneration: UInt64 = 0
    var isCapturing = false
    var lastDragRefresh: ContinuousClock.Instant = .now

    isolated deinit {
        setKeyboardCapture(false)
        stopObservingDeviceSet()
        studioWatcher?.cancel()
        studioWatcher = nil
        externalSyncTask?.cancel()
        chromeTask?.cancel()
        hingeTask?.cancel()
        waitingPlaceholderTask?.cancel()
        transitionOverlayTask?.cancel()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    override func loadView() {
        configureDeviceActions()
        configureInputActions()

        let container = NSView(frame: .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let hosting = NSHostingView(
            rootView: SimulatorSidebarView(model: model, liveDisplayController: liveDisplayController))
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        container.addSubview(hosting)

        let leadingInset = max(0, PaneSurfaceView.gap - PaneSurfaceView.margin)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leadingInset),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -PaneSurfaceView.margin),
            hosting.topAnchor.constraint(
                equalTo: container.safeAreaLayoutGuide.topAnchor,
                constant: PaneSurfaceView.margin - TerminalLayout.titlebarOverlap),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -PaneSurfaceView.margin),
        ])

        view = container
        refreshCanvasAppearance()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshCanvasAppearance),
            name: AppearanceController.didChange, object: nil)
    }

    // Match native buttons and SwiftUI labels to the terminal canvas, even with a custom theme.
    @objc private func refreshCanvasAppearance() {
        let name: NSAppearance.Name = PaneSurfaceView.isLightCanvas ? .aqua : .darkAqua
        if view.appearance?.name != name { view.appearance = NSAppearance(named: name) }
        model.canvasColor = PaneSurfaceView.canvasColor
    }
}

extension SimulatorSidebarViewController {
    private func configureDeviceActions() {
        model.onSelectDevice = { [weak self] device in self?.selectDevice(device) }
        model.onBootSelectedDevice = { [weak self] in self?.bootSelectedDevice() }
        model.onRetryStream = { [weak self] in self?.retryStream() }
        model.onRefreshDevices = { [weak self] in self?.refreshDevices(autoAttachBooted: false) }
        model.onCreateDevice = { [weak self] in self?.presentCreateDeviceSheet() }
        model.onRestartDevice = { [weak self] in self?.restartActiveDevice() }
        model.onEraseDevice = { [weak self] in self?.confirmAndEraseSelectedDevice() }
        model.onShowInFinder = { [weak self] in self?.showSelectedDeviceInFinder() }
        model.onDeleteSelectedDevice = { [weak self] in self?.confirmAndDeleteSelectedDevice() }
        model.onToggleKeyboardCapture = { [weak self] in
            guard let self else { return }
            self.setKeyboardCapture(!self.model.isCapturingKeyboard)
        }
        model.onToggleSlowAnimations = { [weak self] enabled in
            guard let self, let udid = self.model.device?.udid, self.model.isActiveBooted else { return }
            if AndroidEmulatorManager.isAndroidUDID(udid) {
                Task { [weak self] in
                    do {
                        try await AndroidEmulatorManager.setSlowAnimations(udid: udid, enabled: enabled)
                    } catch {
                        await MainActor.run {
                            self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                            self?.model.isSlowAnimationsEnabled = !enabled
                        }
                    }
                }
            } else {
                SimulatorHIDBridge.shared.postDarwinNotification(
                    udid: udid,
                    name: "com.apple.UIKit.SimulatorToggleSlowAnimations"
                ) { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.model.hidError = message
                        self?.model.isSlowAnimationsEnabled = !enabled
                    }
                }
            }
            self.refreshPreviewSoon()
        }
    }

    private func configureInputActions() {
        model.onDropAppBundle = { [weak self] url in self?.installAndLaunchDroppedApp(url) }
        model.onShowToast = { [weak self] message in self?.showToast(message) }
        model.onCaptureScreenshot = { [weak self] in self?.captureScreenshotToDesktop() }
        model.onText = { [weak self] text in
            guard let self, let id = self.model.device?.udid, self.model.isActiveBooted else { return }
            Task { [weak self] in
                do {
                    try await SimulatorAutomation.input(text, udid: id)
                } catch {
                    guard self?.model.device?.udid == id else { return }
                    self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
        model.onToggleRecording = { [weak self] in self?.toggleRecording() }
        model.onToggleHinge = { [weak self] in self?.toggleHinge() }
        model.onRotate = { [weak self] direction in self?.rotateDevice(direction) }
        model.onPressHome = { [weak self] in self?.pressHardwareButton(.home) }
        model.onPressBack = { [weak self] in self?.pressAndroidKey(.back) }
        model.onPressRecents = { [weak self] in self?.pressAndroidKey(.overview) }
        model.onAndroidKey = { [weak self] key, action in self?.pressAndroidKey(key, action: action) }
        model.onAndroidDisplaySize = { [weak self] size in
            self?.androidDisplayPixelSize = size
            self?.androidScreenStream?.setDisplayPixelSize(size)
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let changed = (notification.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { self?.windowOcclusionChanged(changed) }
        }
        model.onPressHIDButton = { [weak self] usagePage, usage in
            self?.pressHIDButton(usagePage: usagePage, usage: usage)
        }
        model.onSetHIDButton = { [weak self] usagePage, usage, down in
            self?.setHIDButton(usagePage: usagePage, usage: usage, down: down)
        }
        model.onTouch = { [weak self] point, phase in
            self?.handleTouch(normalizedPoint: point, phase: phase)
        }
        model.onShutdownDevice = { [weak self] in self?.shutdownActiveDevice() }
        model.onClose = { [weak self] shutdown in self?.onCloseRequested?(shutdown) }
    }

    func syncSidebarWidths(portrait: CGFloat, landscape: CGFloat) {
        if abs(model.portraitTargetWidth - portrait) > 0.5 {
            model.portraitTargetWidth = portrait
        }
        if abs(model.landscapeTargetWidth - landscape) > 0.5 {
            model.landscapeTargetWidth = landscape
        }
    }

    func openManually() {
        isPanelOpen = true
        startObservingDeviceSet()
        refreshDevices(autoAttachBooted: true)
    }

    func refreshDevicesIfVisible() {
        guard isPanelOpen else { return }
        startObservingDeviceSet()
        refreshDevices(autoAttachBooted: false)
    }

    func show(device: CortaIPCDevice, bundleId: String?, initialImage: NSImage?, isBooting: Bool) {
        isPanelOpen = true
        bootTask?.cancel()
        bootTask = nil
        startObservingDeviceSet()
        if model.device?.udid.simulatorKey != device.udid.simulatorKey {
            stopActiveRecordingIfNeeded()
            stopPolling()
            stopLiveStream()
            model.previewImage = nil
            setKeyboardCapture(false)
        }
        model.device = device
        model.selectedDeviceUDID = device.udid
        updateChromeProfile(for: device)
        model.bundleId = bundleId
        model.isBooting = isBooting
        model.lastError = nil
        model.hidError = nil
        if let initialImage {
            model.previewImage = initialImage
        } else if isBooting {
            model.previewImage = nil
        }

        if isBooting {
            stopLiveStream(animateSidebar: true)
            stopPolling()
        } else if device.state == "Booted" {
            if !AndroidEmulatorManager.isAndroidUDID(device.udid) {
                SimulatorHIDBridge.shared.warmUp(udid: device.udid)
            }
            startLiveStream(for: device.udid)
        }
        refreshDevices(autoAttachBooted: false)
    }

    func updatePreview(from screenshotPath: String) {
        if let image = NSImage(contentsOfFile: screenshotPath) {
            model.previewImage = image
            model.lastError = nil
        }
    }

    func stop() {
        isPanelOpen = false
        refreshTask?.cancel()
        refreshTask = nil
        model.isLoadingDevices = false
        model.isBooting = false
        pendingRefresh = false
        setKeyboardCapture(false)
        model.isShowingTextInput = false
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        stopObservingDeviceSet()
        studioWatcher?.cancel()
        studioWatcher = nil
        externalSyncTask?.cancel()
        externalSyncTask = nil
        chromeTask?.cancel()
        chromeTask = nil
        stopActiveRecordingIfNeeded()
        stopLiveStream()
        stopPolling()
        liveDisplayController.setPaused(true)
        bootTask?.cancel()
        bootTask = nil
        toastTask?.cancel()
        toastTask = nil
        waitingPlaceholderTask?.cancel()
        waitingPlaceholderTask = nil
        clearTransitionOverlay()
    }
}
