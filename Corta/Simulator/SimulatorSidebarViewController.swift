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
    var panelTask: Task<Void, Never>?
    var geometryTask: Task<Void, Never>?
    var connectionTask: Task<Void, Never>?
    var rotationTask: Task<Void, Never>?
    var firstFrameTask: Task<Void, Never>?
    var suspensionTask: Task<Void, Never>?
    var softPaused = false
    var isSuspended = false
    var inputSession = SimulatorInputSession()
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
    var toastTask: Task<Void, Never>?
    var waitingPlaceholderTask: Task<Void, Never>?
    var transitionOverlayTask: Task<Void, Never>?
    var pendingIncomingBlurTransition = false
    var queuedIncomingSnapshot: SimulatorStageTransitionSnapshot?
    var isOutgoingBeatFinished = true
    var externalSyncTask: Task<Void, Never>?
    var chromeTask: Task<Void, Never>?
    var keyboardEventMonitor: Any?
    var mouseOutsideMonitor: Any?
    var lastModifierFlags: NSEvent.ModifierFlags = []
    var pendingRefresh = false
    var isRotatingLocally = false
    var rotationGeneration: UInt64 = 0
    var isCapturing = false
    var lastDragRefresh: ContinuousClock.Instant = .now

    isolated deinit {
        setKeyboardCapture(false)
        stopObservingDeviceSet()
        externalSyncTask?.cancel()
        chromeTask?.cancel()
        hingeTask?.cancel()
        waitingPlaceholderTask?.cancel()
        transitionOverlayTask?.cancel()
        panelTask?.cancel()
        geometryTask?.cancel()
        connectionTask?.cancel()
        rotationTask?.cancel()
        firstFrameTask?.cancel()
        suspensionTask?.cancel()
        inputSession.cancel()
        screenStream?.stop()
        androidScreenStream?.stop()
        SimulatorLifecycleTracker.shared.attach(nil, window: model.windowID)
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
            guard let self, let target = self.model.actionTarget else { return }
            let udid = target.udid
            if AndroidEmulatorManager.isAndroidUDID(udid) {
                Task { [weak self] in
                    do {
                        try await AndroidEmulatorManager.setSlowAnimations(udid: udid, enabled: enabled)
                    } catch {
                        await MainActor.run {
                            guard self?.model.actionTarget == target else { return }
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
                        guard self?.model.actionTarget == target else { return }
                        self?.model.hidError = message
                        self?.model.isSlowAnimationsEnabled = !enabled
                    }
                }
            }
            self.refreshPreviewSoon()
        }
    }

    private func configureInputActions() {
        model.onDropAppBundle = { [weak self] url, target in
            Task { [weak self] in
                await self?.installAndLaunchDroppedApp(url, target: target, install: target.install)
            }
        }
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
        model.onChangePreviewStyle = { [weak self] in self?.synchronizePipeline() }
        model.onNativePoseSettled = { [weak self] in self?.refreshNativePanel(afterMotion: true) }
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
        if let id = model.device?.udid {
            model.isBooting = SimulatorDeviceRegistry.shared.isStarting(id)
        }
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
        let isBooting = isBooting || SimulatorDeviceRegistry.shared.isStarting(device.udid)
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
            connectBootedDevice(device.udid)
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
        model.invalidateActions()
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
        externalSyncTask?.cancel()
        externalSyncTask = nil
        chromeTask?.cancel()
        chromeTask = nil
        stopActiveRecordingIfNeeded()
        stopLiveStream()
        stopPolling()
        liveDisplayController.setPaused(true)
        toastTask?.cancel()
        toastTask = nil
        waitingPlaceholderTask?.cancel()
        waitingPlaceholderTask = nil
        clearTransitionOverlay()
    }
}
