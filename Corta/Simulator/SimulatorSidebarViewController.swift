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
    var availableDevices: [CortaIPCDevice] = []
    var selectedDeviceUDID: String?
    var device: CortaIPCDevice?
    var bundleId: String?
    var previewImage: NSImage?
    var hasLiveStream = false
    var liveSurfaceSize: CGSize = .zero
    var chromeProfile: SimulatorDeviceChromeProfile = .defaultPhone
    var orientation: SimctlManager.PhysicalOrientation = .portrait
    var rotationDegrees: Double = 0
    var portraitTargetWidth: CGFloat = SimulatorSidebarViewController.defaultWidth
    var landscapeTargetWidth: CGFloat = SimulatorSidebarViewController.defaultLandscapeWidth
    var isBooting = false
    var isLoadingDevices = false
    var isRecording = false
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
    private static let refreshInterval: TimeInterval = 1.0

    let model = SimulatorSidebarModel()
    let liveDisplayController = SimulatorLiveDisplayController()
    var onCloseRequested: ((Bool) -> Void)?
    var onOrientationChanged: ((Bool, Bool) -> Void)?

    private var screenStream: SimulatorScreenStream?
    private var androidScreenStream: AndroidScreenStream?
    /// Set while a stream is being set up, so a refresh cannot start a second.
    private var pendingAndroidStreamUDID: String?
    private var androidDisplayPixelSize: CGSize = .zero
    private var reportedLandscape = false
    private var occlusionObserver: (any NSObjectProtocol)?
    private var activeRecorder: SimulatorVideoRecorder?
    private var activeAndroidRecorder: AndroidVideoRecorder?
    private var refreshTimer: Timer?
    private var captureTask: Task<Void, Never>?
    private var bootTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var externalSyncTask: Task<Void, Never>?
    private var chromeTask: Task<Void, Never>?
    private var deviceSetObserverToken: UInt64?
    private var studioWatcher: AndroidStudioSyncWatcher?
    private var keyboardEventMonitor: Any?
    private var mouseOutsideMonitor: Any?
    private var lastModifierFlags: NSEvent.ModifierFlags = []
    private var isRegisteringObserver = false
    private var pendingRefresh = false
    private var isRotatingLocally = false
    /// Last `uiOrientation` reported by the live framebuffer. Device
    /// orientation from `devicectl` can disagree with the UI (home screen
    /// stays portrait), so chrome follows this value.
    private var lastStreamOrientationRaw: UInt32?
    private var isCapturing = false
    private var lastDragRefresh: ContinuousClock.Instant = .now

    isolated deinit {
        setKeyboardCapture(false)
        stopObservingDeviceSet()
        studioWatcher?.cancel()
        studioWatcher = nil
        externalSyncTask?.cancel()
        chromeTask?.cancel()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    override func loadView() {
        model.onSelectDevice = { [weak self] device in self?.selectDevice(device) }
        model.onBootSelectedDevice = { [weak self] in self?.bootSelectedDevice() }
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
        model.onDropAppBundle = { [weak self] url in self?.installAndLaunchDroppedApp(url) }
        model.onShowToast = { [weak self] message in self?.showToast(message) }
        model.onCaptureScreenshot = { [weak self] in self?.captureScreenshotToDesktop() }
        model.onToggleRecording = { [weak self] in self?.toggleRecording() }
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
        startObservingDeviceSet()
        refreshDevices(autoAttachBooted: true)
    }

    func refreshDevicesIfVisible() {
        startObservingDeviceSet()
        refreshDevices(autoAttachBooted: false)
    }

    func show(device: CortaIPCDevice, bundleId: String?, initialImage: NSImage?, isBooting: Bool) {
        startObservingDeviceSet()
        if model.device?.udid.uppercased() != device.udid.uppercased() {
            stopActiveRecordingIfNeeded()
        }
        model.device = device
        model.selectedDeviceUDID = device.udid
        updateChromeProfile(for: device)
        if let bundleId { model.bundleId = bundleId }
        model.isBooting = isBooting
        model.lastError = nil
        model.hidError = nil
        if let initialImage {
            model.previewImage = initialImage
        } else if isBooting {
            model.previewImage = nil
        }

        if isBooting {
            stopLiveStream()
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
        setKeyboardCapture(false)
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
        liveDisplayController.setPaused(false)
        bootTask?.cancel()
        bootTask = nil
        toastTask?.cancel()
        toastTask = nil
    }

    private func setKeyboardCapture(_ enabled: Bool) {
        if let monitor = keyboardEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyboardEventMonitor = nil
        }
        if let monitor = mouseOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            mouseOutsideMonitor = nil
        }
        guard enabled, model.isActiveBooted else {
            if model.isCapturingKeyboard {
                model.isCapturingKeyboard = false
            }
            return
        }
        model.isCapturingKeyboard = true
        lastModifierFlags = NSEvent.modifierFlags
        keyboardEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self,
                self.model.isCapturingKeyboard,
                self.model.isActiveBooted,
                let udid = self.model.device?.udid,
                event.window === self.view.window,
                self.view.window?.attachedSheet == nil,
                !self.model.isShowingInspector,
                !self.model.isShowingApps,
                !(self.view.window?.firstResponder is NSTextView),
                !(self.view.window?.firstResponder is NSTextField)
            else {
                return event
            }
            if event.type == .keyDown,
                event.modifierFlags.contains(.command),
                event.charactersIgnoringModifiers?.lowercased() == "q"
            {
                return event
            }
            switch event.type {
            case .keyDown:
                if AndroidEmulatorManager.isAndroidUDID(udid) {
                    AndroidEmulatorManager.sendMacKeyEvent(
                        udid: udid,
                        keyCode: event.keyCode,
                        characters: event.characters,
                        modifiers: event.modifierFlags)
                    return nil
                }
                SimulatorHIDBridge.shared.sendKeyEvent(udid: udid, event: event) { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.model.hidError = message
                    }
                }
                return nil
            case .keyUp:
                if AndroidEmulatorManager.isAndroidUDID(udid) {
                    return nil
                }
                SimulatorHIDBridge.shared.sendKeyEvent(udid: udid, event: event) { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.model.hidError = message
                    }
                }
                return nil
            case .flagsChanged:
                if AndroidEmulatorManager.isAndroidUDID(udid) {
                    self.lastModifierFlags = event.modifierFlags
                    return nil
                }
                let nextFlags = event.modifierFlags
                SimulatorHIDBridge.shared.sendModifierChange(
                    udid: udid,
                    previousFlags: self.lastModifierFlags,
                    currentFlags: nextFlags
                ) { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.model.hidError = message
                    }
                }
                self.lastModifierFlags = nextFlags
                return nil
            default:
                return event
            }
        }
        mouseOutsideMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown]
        ) { [weak self] event in
            guard let self,
                self.model.isCapturingKeyboard,
                event.window === self.view.window
            else { return event }
            let location = self.view.convert(event.locationInWindow, from: nil)
            if !self.view.bounds.contains(location) {
                self.setKeyboardCapture(false)
            }
            return event
        }
        showToast(L10n.text("simulator.sidebar.captureKeyboardActive"))
    }

    private func startObservingDeviceSet() {
        if studioWatcher == nil {
            studioWatcher = AndroidEmulatorManager.startStudioSyncWatcher { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleExternalSyncRefresh()
                }
            }
        } else {
            studioWatcher?.rearm()
        }
        guard deviceSetObserverToken == nil, !isRegisteringObserver else { return }
        isRegisteringObserver = true
        SimulatorHIDBridge.shared.registerDeviceSetObserver(
            onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleExternalSyncRefresh()
                }
            },
            completion: { [weak self] token in
                Task { @MainActor [weak self] in
                    guard let self else {
                        if let token { SimulatorHIDBridge.shared.unregisterDeviceSetObserver(token) }
                        return
                    }
                    self.isRegisteringObserver = false
                    if let existing = self.deviceSetObserverToken, let token {
                        SimulatorHIDBridge.shared.unregisterDeviceSetObserver(token)
                        self.deviceSetObserverToken = existing
                    } else {
                        self.deviceSetObserverToken = token
                    }
                }
            })
    }

    private func stopObservingDeviceSet() {
        isRegisteringObserver = false
        guard let token = deviceSetObserverToken else { return }
        deviceSetObserverToken = nil
        SimulatorHIDBridge.shared.unregisterDeviceSetObserver(token)
    }

    private func scheduleExternalSyncRefresh() {
        externalSyncTask?.cancel()
        externalSyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.refreshDevices(autoAttachBooted: false)
        }
    }

    private func updateChromeProfile(for device: CortaIPCDevice?) {
        chromeTask?.cancel()
        guard let device else {
            model.chromeProfile = .defaultPhone
            return
        }
        let udid = device.udid
        let typeID = SimctlManager.deviceTypeIdentifier(for: udid)
        chromeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let resolved = SimulatorDeviceChrome.resolve(
                udid: udid, deviceTypeIdentifier: typeID)
            await MainActor.run { [weak self] in
                guard let self,
                    self.model.selectedDevice?.udid.uppercased() == udid.uppercased()
                else { return }
                if self.model.chromeProfile != resolved {
                    self.model.chromeProfile = resolved
                }
            }
        }
    }

    func currentDeviceUDID() -> String? {
        model.device?.udid
    }

    private func startLiveStream(for udid: String) {
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            startAndroidLiveStream(for: udid)
            return
        }

        let normalized = udid.uppercased()
        if screenStream?.udid == normalized { return }
        stopLiveStream()

        guard liveDisplayController.isMetalAvailable else {
            startPolling()
            capturePreviewNow()
            return
        }
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        liveDisplayController.setPaused(false)
        let renderer = liveDisplayController.renderer
        let reportState = Mutex<(hasSurface: Bool, size: CGSize, orientation: UInt32)>((false, .zero, 0))
        let stream = SimulatorScreenStream(
            udid: normalized,
            onSurfaceUpdate: { [weak self] surface, orientation in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                renderer.update(surface: surface)
                let changed = reportState.withLock { state -> Bool in
                    if state.hasSurface == hasSurface, state.size == size, state.orientation == orientation {
                        return false
                    }
                    state.hasSurface = hasSurface
                    state.size = size
                    state.orientation = orientation
                    return true
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.screenStream?.udid == normalized else { return }
                    if self.model.hasLiveStream != hasSurface {
                        self.model.hasLiveStream = hasSurface
                    }
                    if hasSurface {
                        self.stopPolling()
                        if self.model.liveSurfaceSize != size {
                            self.model.liveSurfaceSize = size
                        }
                        self.model.lastError = nil
                        self.applyStreamOrientation(orientation)
                    } else {
                        self.scheduleExternalSyncRefresh()
                    }
                }
            },
            onFrame: {
                renderer.notifyFrame()
            },
            onOrientationChange: { [weak self] orientation in
                Task { @MainActor [weak self] in
                    guard let self, self.screenStream?.udid == normalized else { return }
                    self.applyStreamOrientation(orientation)
                }
            },
            onFailure: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.screenStream?.udid == normalized else { return }
                    self.stopLiveStream()
                    if self.model.isActiveBooted, self.refreshTimer == nil {
                        self.startPolling()
                        self.capturePreviewNow()
                    }
                }
            })
        screenStream = stream
        stream.start()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self,
                self.screenStream?.udid == normalized,
                !self.model.hasLiveStream,
                self.model.isActiveBooted
            else { return }
            if self.refreshTimer == nil {
                self.startPolling()
            }
            self.capturePreviewNow()
        }
    }

    /// Hidden, covered, or closed panels stop pulling simulator frames.
    /// The last presented drawable stays on the Metal layer.
    private func windowOcclusionChanged(_ changed: ObjectIdentifier?) {
        guard let window = view.window, changed == ObjectIdentifier(window) else { return }
        if window.occlusionState.contains(.visible) {
            liveDisplayController.setPaused(false)
            if model.isActiveBooted, let udid = model.device?.udid,
                screenStream == nil, androidScreenStream == nil, refreshTimer == nil
            {
                startLiveStream(for: udid)
            }
        } else {
            liveDisplayController.setPaused(true)
            pendingAndroidStreamUDID = nil
            screenStream?.stop()
            screenStream = nil
            androidScreenStream?.stop()
            androidScreenStream = nil
            stopPolling()
        }
    }

    private func applyStreamOrientation(_ raw: UInt32) {
        lastStreamOrientationRaw = raw
        guard !isRotatingLocally,
            let orientation = SimctlManager.PhysicalOrientation(rawValue: raw),
            model.orientation != orientation
        else { return }
        setOrientation(orientation, animated: true)
    }

    private func applyPreviewOrientation(from image: NSImage) {
        guard !model.hasLiveStream, !isRotatingLocally else { return }
        let size = image.size
        guard size.width > 1, size.height > 1 else { return }
        if size.width > size.height {
            if !model.orientation.isLandscape {
                setOrientation(.landscapeRight, animated: true)
            }
        } else if model.orientation.isLandscape {
            setOrientation(.portrait, animated: true)
        }
    }

    private func startAndroidLiveStream(for udid: String) {
        if androidScreenStream?.udid == udid || pendingAndroidStreamUDID == udid { return }
        stopLiveStream()
        guard liveDisplayController.isMetalAvailable else {
            startPolling()
            capturePreviewNow()
            return
        }
        // Nothing to draw into while hidden; `windowOcclusionChanged` starts it.
        guard view.window?.occlusionState.contains(.visible) != false else { return }
        pendingAndroidStreamUDID = udid
        Task { [weak self] in
            let serial = await AndroidEmulatorManager.resolvedSerial(for: udid)
            let initialOrientation = await AndroidEmulatorManager.currentOrientation(udid: udid) ?? .portrait
            await MainActor.run {
                guard let self, self.pendingAndroidStreamUDID == udid else { return }
                self.pendingAndroidStreamUDID = nil
                guard self.model.device?.udid == udid, self.model.isActiveBooted else { return }
                guard let serial else {
                    self.startPolling()
                    self.capturePreviewNow()
                    return
                }
                self.setOrientation(initialOrientation, animated: false, forceNotify: true)
                self.openAndroidStream(udid: udid, serial: serial)
            }
        }
    }

    private func openAndroidStream(udid: String, serial: String) {
        let renderer = liveDisplayController.renderer
        let reportState = Mutex<(hasSurface: Bool, size: CGSize)>((false, .zero))
        let stream = AndroidScreenStream(
            udid: udid,
            serial: serial,
            displaySize: AndroidEmulatorManager.panelSize(for: udid),
            onSurfaceUpdate: { [weak self] surface, _ in
                let size = surface.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
                let hasSurface = surface != nil
                renderer.update(surface: surface)
                let changed = reportState.withLock { state -> Bool in
                    if state.hasSurface == hasSurface && state.size == size {
                        return false
                    }
                    state.hasSurface = hasSurface
                    state.size = size
                    return true
                }
                guard changed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.androidScreenStream?.udid == udid else { return }
                    if self.model.hasLiveStream != hasSurface {
                        self.model.hasLiveStream = hasSurface
                    }
                    if hasSurface {
                        self.stopPolling()
                        if self.model.liveSurfaceSize != size {
                            self.model.liveSurfaceSize = size
                        }
                        self.model.lastError = nil
                    }
                }
            },
            onFrame: {
                renderer.notifyFrame()
            },
            onFailure: { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.androidScreenStream?.udid == udid else { return }
                    self.androidScreenStream?.stop()
                    self.androidScreenStream = nil
                    self.liveDisplayController.update(surface: nil)
                    self.model.hasLiveStream = false
                    self.scheduleExternalSyncRefresh()
                    if self.model.isActiveBooted, self.refreshTimer == nil {
                        self.startPolling()
                        self.capturePreviewNow()
                    }
                }
            })
        androidScreenStream = stream
        if androidDisplayPixelSize != .zero { stream.setDisplayPixelSize(androidDisplayPixelSize) }
        stream.start()
    }

    /// The displayed shape: an Android tablet's natural orientation is already
    /// landscape, so turning it makes it tall.
    private var isAndroidNaturalLandscape: Bool {
        model.isAndroid && model.chromeProfile.androidPanelSize.width > model.chromeProfile.androidPanelSize.height
    }

    private func setOrientation(
        _ target: SimctlManager.PhysicalOrientation,
        animated: Bool,
        preferredDelta: Double? = nil,
        forceNotify: Bool = false
    ) {
        let naturalLandscape = isAndroidNaturalLandscape
        let landscapeChanged = model.orientation.isLandscape != target.isLandscape
        model.orientation = target
        let nextDegrees: Double
        if let preferredDelta {
            nextDegrees = model.rotationDegrees + preferredDelta
        } else {
            nextDegrees = Self.nearestAngle(
                target: Self.canonicalDegrees(for: target),
                from: model.rotationDegrees)
        }
        if model.rotationDegrees != nextDegrees {
            model.rotationDegrees = nextDegrees
        }
        if landscapeChanged || forceNotify {
            reportedLandscape = target.isLandscape != naturalLandscape
            onOrientationChanged?(reportedLandscape, animated)
        }
    }

    private static func canonicalDegrees(for orientation: SimctlManager.PhysicalOrientation) -> Double {
        switch orientation {
        case .portrait: 0
        case .landscapeRight: 90
        case .portraitUpsideDown: 180
        case .landscapeLeft: -90
        }
    }

    private static func nearestAngle(target canonical: Double, from current: Double) -> Double {
        var delta = (canonical - current).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        return current + delta
    }

    private func stopLiveStream() {
        screenStream?.stop()
        screenStream = nil
        lastStreamOrientationRaw = nil
        androidScreenStream?.stop()
        androidScreenStream = nil
        pendingAndroidStreamUDID = nil
        liveDisplayController.update(surface: nil)
        if model.hasLiveStream {
            model.hasLiveStream = false
        }
        if model.liveSurfaceSize != .zero {
            model.liveSurfaceSize = .zero
        }
        if reportedLandscape || model.orientation != .portrait || model.rotationDegrees != 0 {
            model.orientation = .portrait
            model.rotationDegrees = 0
            reportedLandscape = false
            onOrientationChanged?(false, false)
        }
    }

    private func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
    }

    private func startPolling() {
        stopPolling()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.capturePreviewNow()
            }
        }
        timer.tolerance = 0.15
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshDevices(autoAttachBooted: Bool, preferredUDID: String? = nil) {
        if model.isLoadingDevices {
            pendingRefresh = true
            return
        }
        model.isLoadingDevices = true
        pendingRefresh = false
        let previousDevices = model.availableDevices
        Task { [weak self] in
            async let iosResult: Result<[CortaIPCDevice], Error> = {
                do {
                    return .success(try await SimctlManager.listDevices())
                } catch {
                    return .failure(error)
                }
            }()
            async let androidList = AndroidEmulatorManager.listDevices()

            let (iosRes, androidDevices) = await (iosResult, androidList)
            let iosDevices: [CortaIPCDevice]
            let iosError: Error?
            switch iosRes {
            case .success(let list):
                iosDevices = list
                iosError = nil
            case .failure(let error):
                // Keep the last good iOS list so a transient simctl timeout
                // does not blank a live panel.
                iosDevices = previousDevices.filter { $0.platform != "android" }
                iosError = error
            }
            let devices = (iosDevices + androidDevices).sorted { lhs, rhs in
                let lhsBooted = lhs.state == "Booted"
                let rhsBooted = rhs.state == "Booted"
                if lhsBooted != rhsBooted { return lhsBooted }
                if lhs.platform != rhs.platform { return lhs.platform == "ios" }
                return false
            }

            await MainActor.run {
                guard let self else { return }
                self.model.isLoadingDevices = false
                if let iosError {
                    if devices.isEmpty {
                        self.model.lastError = (iosError as? CortaIPCError)?.message ?? iosError.localizedDescription
                    }
                } else {
                    self.model.lastError = nil
                    if self.model.hidError?.localizedCaseInsensitiveContains("timed out") == true {
                        self.model.hidError = nil
                    }
                }
                self.model.availableDevices = devices

                if let preferredUDID,
                    let preferred = devices.first(where: { $0.udid.caseInsensitiveCompare(preferredUDID) == .orderedSame })
                {
                    self.selectDevice(preferred)
                    self.drainPendingRefreshIfNeeded()
                    return
                }

                if let current = self.model.device,
                    let refreshed = devices.first(where: { $0.udid == current.udid })
                {
                    self.model.device = refreshed
                    self.updateChromeProfile(for: refreshed)
                    let activeStreamMatches = AndroidEmulatorManager.isAndroidUDID(refreshed.udid)
                        ? self.androidScreenStream?.udid == refreshed.udid
                        : self.screenStream?.udid == refreshed.udid.uppercased()
                    if refreshed.state == "Booted", !self.model.isBooting, !activeStreamMatches {
                        if !AndroidEmulatorManager.isAndroidUDID(refreshed.udid) {
                            SimulatorHIDBridge.shared.warmUp(udid: refreshed.udid)
                        }
                        self.startLiveStream(for: refreshed.udid)
                    } else if refreshed.state != "Booted", !self.model.isBooting {
                        self.handleExternalShutdown(udid: refreshed.udid)
                    }
                } else if self.model.device != nil {
                    if let deleted = self.model.device {
                        self.handleExternalShutdown(udid: deleted.udid)
                    }
                    let next = devices.first(where: { $0.state == "Booted" })
                        ?? devices.first(where: { $0.name.hasPrefix("iPhone") })
                        ?? devices.first
                    self.model.device = next
                    self.model.selectedDeviceUDID = next?.udid
                    self.updateChromeProfile(for: next)
                    if let next, next.state == "Booted" {
                        if !AndroidEmulatorManager.isAndroidUDID(next.udid) {
                            SimulatorHIDBridge.shared.warmUp(udid: next.udid)
                        }
                        self.startLiveStream(for: next.udid)
                    }
                } else if autoAttachBooted,
                    let booted = devices.first(where: { $0.state == "Booted" })
                {
                    self.model.device = booted
                    self.model.selectedDeviceUDID = booted.udid
                    self.model.isBooting = false
                    self.updateChromeProfile(for: booted)
                    if !AndroidEmulatorManager.isAndroidUDID(booted.udid) {
                        SimulatorHIDBridge.shared.warmUp(udid: booted.udid)
                    }
                    self.startLiveStream(for: booted.udid)
                } else if self.model.selectedDeviceUDID == nil {
                    let preferred = devices.first(where: { $0.state == "Booted" })
                        ?? devices.first(where: { $0.name.hasPrefix("iPhone") })
                        ?? devices.first
                    self.model.selectedDeviceUDID = preferred?.udid
                    if self.model.device == nil {
                        self.model.device = preferred
                    }
                    self.updateChromeProfile(for: preferred)
                }
                self.drainPendingRefreshIfNeeded()
            }
        }
    }

    private func drainPendingRefreshIfNeeded() {
        guard pendingRefresh else { return }
        pendingRefresh = false
        refreshDevices(autoAttachBooted: false)
    }

    private func handleExternalShutdown(udid: String) {
        let hadActiveState = screenStream != nil
            || androidScreenStream != nil
            || refreshTimer != nil
            || activeRecorder != nil
            || activeAndroidRecorder != nil
            || model.hasLiveStream
            || model.previewImage != nil
            || model.bundleId != nil
        guard hadActiveState else { return }
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        stopLiveStream()
        stopPolling()
        if !AndroidEmulatorManager.isAndroidUDID(udid) {
            SimulatorHIDBridge.shared.invalidate(udid: udid)
        }
        SimulatorLifecycleTracker.shared.markShutdown(udid: udid)
        model.previewImage = nil
        model.bundleId = nil
        model.hidError = nil
        model.isSlowAnimationsEnabled = false
        model.activeLocationID = "none"
    }

    private func selectDevice(_ chosen: CortaIPCDevice) {
        if model.device?.udid.uppercased() != chosen.udid.uppercased() {
            stopActiveRecordingIfNeeded()
            setKeyboardCapture(false)
            model.isShowingInspector = false
            model.isShowingApps = false
            model.isSlowAnimationsEnabled = false
            model.activeLocationID = "none"
        }
        model.selectedDeviceUDID = chosen.udid
        model.device = chosen
        model.bundleId = nil
        model.lastError = nil
        model.hidError = nil
        updateChromeProfile(for: chosen)
        if chosen.state == "Booted" {
            model.isBooting = false
            if !AndroidEmulatorManager.isAndroidUDID(chosen.udid) {
                SimulatorHIDBridge.shared.warmUp(udid: chosen.udid)
            }
            startLiveStream(for: chosen.udid)
        } else {
            stopLiveStream()
            stopPolling()
            model.previewImage = nil
            model.isBooting = false
        }
    }

    private func bootSelectedDevice() {
        guard let target = model.selectedDevice else { return }
        let wasAlreadyBooted = target.state == "Booted"
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        bootTask?.cancel()
        stopLiveStream()
        stopPolling()
        model.device = target
        model.selectedDeviceUDID = target.udid
        model.isBooting = true
        model.previewImage = nil
        model.lastError = nil
        model.hidError = nil
        updateChromeProfile(for: target)

        bootTask = Task { [weak self] in
            do {
                if isAndroid {
                    _ = try await AndroidEmulatorManager.bootIfNeeded(udid: target.udid)
                } else {
                    try await SimctlManager.bootIfNeeded(udid: target.udid)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    var booted = target
                    booted.state = "Booted"
                    self.model.device = booted
                    self.model.isBooting = false
                    if !wasAlreadyBooted {
                        SimulatorLifecycleTracker.shared.markBootedByCorta(udid: booted.udid)
                    }
                    if !isAndroid {
                        SimulatorHIDBridge.shared.warmUp(udid: booted.udid)
                    }
                    self.startLiveStream(for: booted.udid)
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.model.isBooting = false
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func shutdownActiveDevice() {
        guard let active = model.device else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(active.udid)
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        stopLiveStream()
        stopPolling()
        if !isAndroid {
            SimulatorHIDBridge.shared.invalidate(udid: active.udid)
        }
        SimulatorLifecycleTracker.shared.markShutdown(udid: active.udid)
        model.previewImage = nil
        model.lastError = nil
        model.hidError = nil
        model.isSlowAnimationsEnabled = false
        model.activeLocationID = "none"
        Task { [weak self] in
            do {
                if isAndroid {
                    try await AndroidEmulatorManager.shutdown(udid: active.udid)
                } else {
                    try await SimctlManager.shutdown(udid: active.udid)
                }
                await MainActor.run {
                    guard let self else { return }
                    var shut = active
                    shut.state = "Shutdown"
                    self.model.device = shut
                    self.model.bundleId = nil
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                await MainActor.run {
                    self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func presentCreateDeviceSheet() {
        var sheetController: NSHostingController<SimulatorCreateSheet>?
        let sheetView = SimulatorCreateSheet(
            onCreated: { [weak self] newUDID in
                if let controller = sheetController {
                    self?.dismiss(controller)
                }
                self?.refreshDevices(autoAttachBooted: false, preferredUDID: newUDID)
                self?.showToast(L10n.text("simulator.sidebar.deviceCreated"))
            },
            onCancel: { [weak self] in
                if let controller = sheetController {
                    self?.dismiss(controller)
                }
            })
        let controller = NSHostingController(rootView: sheetView)
        sheetController = controller
        presentAsSheet(controller)
    }

    private func restartActiveDevice() {
        guard let active = model.device, model.isActiveBooted else { return }
        stopActiveRecordingIfNeeded()
        setKeyboardCapture(false)
        model.isShowingDevicePicker = false
        model.isShowingInspector = false
        model.isShowingApps = false
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(active.udid)
        bootTask?.cancel()
        stopLiveStream()
        stopPolling()
        if !isAndroid {
            SimulatorHIDBridge.shared.invalidate(udid: active.udid)
        }
        model.isBooting = true
        model.previewImage = nil
        model.lastError = nil
        model.hidError = nil
        model.isSlowAnimationsEnabled = false

        bootTask = Task { [weak self] in
            do {
                if isAndroid {
                    try await AndroidEmulatorManager.restart(udid: active.udid)
                } else {
                    try await SimctlManager.restart(udid: active.udid)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    var booted = active
                    booted.state = "Booted"
                    self.model.device = booted
                    self.model.isBooting = false
                    if !isAndroid {
                        SimulatorHIDBridge.shared.warmUp(udid: booted.udid)
                    }
                    self.startLiveStream(for: booted.udid)
                    self.refreshDevices(autoAttachBooted: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.model.isBooting = false
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func confirmAndEraseSelectedDevice() {
        guard let target = model.selectedDevice else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.format("simulator.sidebar.eraseConfirmTitle", target.name)
        alert.informativeText = L10n.text("simulator.sidebar.eraseConfirmMessage")
        alert.addButton(withTitle: L10n.text("simulator.sidebar.eraseConfirmAction"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        if let eraseButton = alert.buttons.first {
            eraseButton.hasDestructiveAction = true
        }

        let performErase: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.model.device?.udid.uppercased() == target.udid.uppercased() {
                self.stopActiveRecordingIfNeeded()
                self.setKeyboardCapture(false)
                self.model.isShowingInspector = false
                self.model.isShowingApps = false
                self.stopLiveStream()
                self.stopPolling()
                self.model.previewImage = nil
                self.model.bundleId = nil
                self.model.isSlowAnimationsEnabled = false
                self.model.activeLocationID = "none"
            }
            let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
            if !isAndroid {
                SimulatorHIDBridge.shared.invalidate(udid: target.udid)
            }
            SimulatorLifecycleTracker.shared.markShutdown(udid: target.udid)
            Task { [weak self] in
                do {
                    if isAndroid {
                        try await AndroidEmulatorManager.erase(udid: target.udid)
                    } else {
                        try await SimctlManager.erase(udid: target.udid)
                    }
                    await MainActor.run {
                        guard let self else { return }
                        self.showToast(L10n.text("simulator.sidebar.deviceErased"))
                        self.refreshDevices(autoAttachBooted: false)
                    }
                } catch {
                    await MainActor.run {
                        self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    }
                }
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    MainActor.assumeIsolated { performErase() }
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            performErase()
        }
    }

    private func showSelectedDeviceInFinder() {
        guard let target = model.selectedDevice else { return }
        let url: URL
        if AndroidEmulatorManager.isAndroidUDID(target.udid) {
            guard let avdDir = AndroidEmulatorManager.avdDirectoryURL(for: target.udid) else { return }
            url = avdDir
        } else {
            url = SimulatorHIDBridge.shared.deviceDataDirectoryURL(for: target.udid)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            model.lastError = url.path
        }
    }

    private func installAndLaunchDroppedApp(_ url: URL) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        Task { [weak self] in
            do {
                let bundleID: String
                if isAndroid {
                    bundleID = try await AndroidEmulatorManager.installAndLaunch(
                        udid: udid, apkPath: url.path, packageName: nil)
                } else {
                    bundleID = try await SimctlManager.installAndLaunch(
                        udid: udid, appPath: url.path, bundleId: nil)
                }
                await MainActor.run {
                    guard let self else { return }
                    self.model.bundleId = bundleID
                    self.model.hidError = nil
                    self.showToast(L10n.format("simulator.apps.installedToast", url.lastPathComponent))
                    self.refreshPreviewSoon()
                }
            } catch {
                await MainActor.run {
                    self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func confirmAndDeleteSelectedDevice() {
        guard let target = model.selectedDevice else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.format("simulator.sidebar.deleteConfirmTitle", target.name)
        alert.informativeText = L10n.text("simulator.sidebar.deleteConfirmMessage")
        alert.addButton(withTitle: L10n.text("simulator.sidebar.deleteConfirmAction"))
        alert.addButton(withTitle: L10n.text("common.cancel"))
        if let deleteButton = alert.buttons.first {
            deleteButton.hasDestructiveAction = true
        }

        let performDelete: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.model.device?.udid.uppercased() == target.udid.uppercased() {
                self.stopActiveRecordingIfNeeded()
                self.stopLiveStream()
                self.stopPolling()
                self.model.previewImage = nil
                self.model.bundleId = nil
            }
            let isAndroid = AndroidEmulatorManager.isAndroidUDID(target.udid)
            if !isAndroid {
                SimulatorHIDBridge.shared.invalidate(udid: target.udid)
            }
            SimulatorLifecycleTracker.shared.markShutdown(udid: target.udid)
            Task { [weak self] in
                do {
                    if isAndroid {
                        try await AndroidEmulatorManager.deleteAVD(udid: target.udid)
                    } else {
                        try await SimctlManager.deleteDevice(udid: target.udid)
                    }
                    await MainActor.run {
                        guard let self else { return }
                        self.showToast(L10n.text("simulator.sidebar.deviceDeleted"))
                        self.refreshDevices(autoAttachBooted: false)
                    }
                } catch {
                    await MainActor.run {
                        self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    }
                }
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    MainActor.assumeIsolated { performDelete() }
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            performDelete()
        }
    }

    private func capturePreviewNow() {
        guard let active = model.device,
            active.state == "Booted",
            !model.isBooting,
            !model.hasLiveStream,
            !isCapturing,
            view.window?.occlusionState.contains(.visible) != false
        else { return }
        isCapturing = true
        let udid = active.udid
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        captureTask = Task { [weak self] in
            do {
                let image = isAndroid
                    ? try await AndroidEmulatorManager.capturePreviewImage(udid: udid)
                    : try await SimctlManager.capturePreviewImage(udid: udid)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.isCapturing = false
                    if let image {
                        self.model.previewImage = image
                        self.model.lastError = nil
                        self.applyPreviewOrientation(from: image)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    self.isCapturing = false
                    self.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func captureScreenshotToDesktop() {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        Task { [weak self] in
            do {
                let path = isAndroid
                    ? try await AndroidEmulatorManager.captureScreenshotToDesktop(udid: udid)
                    : try await SimctlManager.captureScreenshotToDesktop(udid: udid)
                await MainActor.run {
                    if self?.model.hasLiveStream == false {
                        self?.updatePreview(from: path)
                    }
                    self?.showToast(L10n.text("simulator.sidebar.savedToDesktop"))
                }
            } catch {
                await MainActor.run {
                    self?.model.lastError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func toggleRecording() {
        if let recorder = activeRecorder {
            activeRecorder = nil
            model.isRecording = false
            Task { [weak self] in
                _ = await recorder.stop()
                await MainActor.run {
                    self?.showToast(L10n.text("simulator.sidebar.recordingSaved"))
                }
            }
            return
        }
        if let recorder = activeAndroidRecorder {
            activeAndroidRecorder = nil
            model.isRecording = false
            Task { [weak self] in
                _ = await recorder.stop()
                await MainActor.run {
                    self?.showToast(L10n.text("simulator.sidebar.recordingSaved"))
                }
            }
            return
        }
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            Task { [weak self] in
                do {
                    let recorder = try await AndroidEmulatorManager.startRecordingToDesktop(udid: udid)
                    await MainActor.run {
                        self?.activeAndroidRecorder = recorder
                        self?.model.isRecording = true
                        self?.model.hidError = nil
                    }
                } catch {
                    await MainActor.run {
                        self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                    }
                }
            }
            return
        }
        do {
            activeRecorder = try SimctlManager.startRecordingToDesktop(udid: udid)
            model.isRecording = true
            model.hidError = nil
        } catch {
            model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
        }
    }

    private func stopActiveRecordingIfNeeded() {
        if let recorder = activeRecorder {
            activeRecorder = nil
            model.isRecording = false
            Task { _ = await recorder.stop() }
        }
        if let recorder = activeAndroidRecorder {
            activeAndroidRecorder = nil
            model.isRecording = false
            Task { _ = await recorder.stop() }
        }
    }

    private func handleTouch(normalizedPoint: CGPoint, phase: SimulatorHIDBridge.TouchPhase) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            AndroidEmulatorManager.enqueueTouch(
                udid: udid,
                normalizedPoint: normalizedPoint,
                phase: phase)
            if !model.hasLiveStream, phase == .ended {
                refreshPreviewSoon()
            }
            return
        }
        SimulatorHIDBridge.shared.enqueueTouch(
            udid: udid,
            normalizedPoint: normalizedPoint,
            phase: phase,
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.model.hidError = message
                }
            },
            onSuccess: { [weak self] in
                Task { @MainActor [weak self] in
                    if self?.model.hidError != nil {
                        self?.model.hidError = nil
                    }
                }
            })
        guard !model.hasLiveStream else { return }
        switch phase {
        case .began:
            lastDragRefresh = .now
        case .moved:
            let now = ContinuousClock.now
            if now - lastDragRefresh >= .milliseconds(220) {
                lastDragRefresh = now
                capturePreviewNow()
            }
        case .ended:
            for delayMs in [150, 450, 900] {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    self?.capturePreviewNow()
                }
            }
        }
    }

    private func pressHardwareButton(_ button: SimulatorHIDBridge.HardwareButton) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            let key: AndroidEmulatorManager.HardwareKey = switch button {
            case .home: .home
            case .lock: .power
            case .volumeUp: .volumeUp
            case .volumeDown: .volumeDown
            }
            pressAndroidKey(key)
            return
        }
        SimulatorHIDBridge.shared.pressButton(udid: udid, button: button) { [weak self] message in
            Task { @MainActor [weak self] in
                self?.model.hidError = message
            }
        }
        if !model.hasLiveStream {
            refreshPreviewSoon()
        }
    }

    private func pressHIDButton(usagePage: UInt32, usage: UInt32) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        SimulatorHIDBridge.shared.pressHIDUsage(
            udid: udid,
            usagePage: usagePage,
            usage: usage
        ) { [weak self] message in
            Task { @MainActor [weak self] in
                self?.model.hidError = message
            }
        }
        if !model.hasLiveStream {
            refreshPreviewSoon()
        }
    }

    private func pressAndroidKey(
        _ key: AndroidEmulatorManager.HardwareKey,
        action: AndroidEmulatorMessages.KeyAction = .press
    ) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        AndroidEmulatorManager.press(udid: udid, key, action: action)
        if action != .down { refreshPreviewSoon() }
    }

    private func setHIDButton(usagePage: UInt32, usage: UInt32, down: Bool) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        if AndroidEmulatorManager.isAndroidUDID(udid) {
            if down {
                pressHIDButton(usagePage: usagePage, usage: usage)
            }
            return
        }
        SimulatorHIDBridge.shared.setHIDUsage(
            udid: udid,
            usagePage: usagePage,
            usage: usage,
            down: down,
            onError: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.model.hidError = message
                }
            },
            onSuccess: { [weak self] in
                Task { @MainActor [weak self] in
                    if self?.model.hidError != nil {
                        self?.model.hidError = nil
                    }
                }
            }
        )
        if !down, !model.hasLiveStream {
            refreshPreviewSoon()
        }
    }

    private func rotateDevice(_ direction: SimctlManager.RotationDirection) {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        let isAndroid = AndroidEmulatorManager.isAndroidUDID(udid)
        let previous = model.orientation
        let predicted = previous.rotated(direction)
        let delta: Double = direction == .right ? 90 : -90
        isRotatingLocally = true
        setOrientation(predicted, animated: true, preferredDelta: delta)
        Task { [weak self] in
            do {
                let actual: SimctlManager.PhysicalOrientation? = isAndroid
                    ? try await AndroidEmulatorManager.rotate(udid: udid, direction: direction)
                    : try await SimctlManager.rotate(udid: udid, direction: direction)
                await MainActor.run {
                    guard let self else { return }
                    self.isRotatingLocally = false
                    self.model.hidError = nil
                    if self.model.hasLiveStream, let raw = self.lastStreamOrientationRaw {
                        // Home Screen and other portrait-locked UI keep the
                        // framebuffer upright even after the device rotates.
                        self.applyStreamOrientation(raw)
                    } else if let actual, actual != predicted {
                        self.setOrientation(actual, animated: true)
                    }
                    if !self.model.hasLiveStream {
                        self.refreshPreviewSoon()
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.isRotatingLocally = false
                    self.setOrientation(previous, animated: true, preferredDelta: -delta)
                    self.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    private func toggleAppearance() {
        guard let udid = model.device?.udid, model.isActiveBooted else { return }
        Task { [weak self] in
            do {
                _ = try await SimctlManager.toggleAppearance(udid: udid)
                await MainActor.run {
                    guard let self else { return }
                    self.model.hidError = nil
                    if !self.model.hasLiveStream {
                        self.refreshPreviewSoon()
                    }
                }
            } catch {
                await MainActor.run {
                    self?.model.hidError = (error as? CortaIPCError)?.message ?? error.localizedDescription
                }
            }
        }
    }

    func refreshPreviewSoon() {
        guard !model.hasLiveStream else { return }
        for delayMs in [150, 480] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                self?.capturePreviewNow()
            }
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        model.toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.model.toastMessage = nil
            }
        }
    }
}

// MARK: - Isolated Touch Cursor Overlay

/// Separate view owning high-frequency hover/drag `@State` so 120 Hz pointer
/// movement never re-evaluates `SimulatorSidebarView` or `SimulatorLiveDisplayView`.
struct SimulatorTouchOverlayView: View {
    private static let transparentCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: image, hotSpot: .zero)
    }()

    let screenSize: CGSize
    let onTouch: ((CGPoint, SimulatorHIDBridge.TouchPhase) -> Void)?

    @State private var hoverPoint: CGPoint?
    @State private var pressPoint: CGPoint?
    @State private var isDragging = false
    @State private var isPointerInside = false

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let location):
                        isPointerInside = true
                        hoverPoint = clamped(location)
                        Self.transparentCursor.set()
                    case .ended:
                        isPointerInside = false
                        if !isDragging {
                            hoverPoint = nil
                            NSCursor.arrow.set()
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let local = clamped(value.location)
                            hoverPoint = local
                            pressPoint = local
                            Self.transparentCursor.set()
                            let phase: SimulatorHIDBridge.TouchPhase = isDragging ? .moved : .began
                            isDragging = true
                            onTouch?(normalized(local), phase)
                        }
                        .onEnded { value in
                            let local = clamped(value.location)
                            isDragging = false
                            pressPoint = nil
                            if isPointerInside {
                                hoverPoint = local
                            } else {
                                hoverPoint = nil
                                NSCursor.arrow.set()
                            }
                            onTouch?(normalized(local), .ended)
                        }
                )

            if let cursor = pressPoint ?? hoverPoint {
                let isPressed = pressPoint != nil
                let diameter: CGFloat = isPressed ? 11.5 : 14
                Circle()
                    .fill(Color.white.opacity(isPressed ? 0.52 : 0.28))
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.68), lineWidth: 0.75)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.28), lineWidth: 0.5)
                            .padding(-0.5)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
                    .frame(width: diameter, height: diameter)
                    .position(cursor)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 0), screenSize.width),
            y: min(max(point.y, 0), screenSize.height))
    }

    private func normalized(_ local: CGPoint) -> CGPoint {
        CGPoint(
            x: local.x / max(1, screenSize.width),
            y: local.y / max(1, screenSize.height))
    }
}

// MARK: - Pop-Out Hardware Bezel Button

private struct HardwareSideButtonStyle: ButtonStyle {
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let isHovered: Bool

    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        HardwareSideButtonBody(
            edge: edge,
            length: length,
            isHovered: isHovered,
            isPressed: configuration.isPressed)
    }
}

private struct HardwareSideButtonBody: View {
    @Environment(\.colorScheme) private var colorScheme
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let isHovered: Bool
    let isPressed: Bool

    private var isHorizontalEdge: Bool {
        edge == .top || edge == .bottom
    }

    private var protrusion: CGFloat {
        if isPressed { return 1.4 }
        return isHovered ? 4.8 : 2.2
    }

    private var fillColor: Color {
        if colorScheme == .dark {
            return Color(white: isHovered ? 0.52 : 0.36)
        }
        return Color(white: isHovered ? 0.38 : 0.24)
    }

    private var alignment: Alignment {
        switch edge {
        case .left: .trailing
        case .right: .leading
        case .top: .bottom
        case .bottom: .top
        }
    }

    private var shadowOffset: CGSize {
        switch edge {
        case .left: CGSize(width: -0.5, height: 0)
        case .right: CGSize(width: 0.5, height: 0)
        case .top: CGSize(width: 0, height: -0.5)
        case .bottom: CGSize(width: 0, height: 0.5)
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear
            Capsule(style: .continuous)
                .fill(fillColor)
                .frame(
                    width: isHorizontalEdge ? length : protrusion,
                    height: isHorizontalEdge ? protrusion : length)
                .shadow(
                    color: .black.opacity(isHovered ? 0.28 : 0.12),
                    radius: isHovered ? 2 : 0.5,
                    x: shadowOffset.width,
                    y: shadowOffset.height)
        }
        .frame(
            width: isHorizontalEdge ? length + 6 : 10,
            height: isHorizontalEdge ? 10 : length + 6)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: isHovered)
        .animation(.spring(response: 0.14, dampingFraction: 0.8), value: isPressed)
    }
}

/// Isolated hardware bezel button that pops outward smoothly on hover and
/// depresses on click along any device edge without re-evaluating the mockup.
private struct HardwareSideButton: View {
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let help: String?
    let action: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        if let action {
            Button(action: action) { EmptyView() }
                .buttonStyle(HardwareSideButtonStyle(edge: edge, length: length, isHovered: isHovered))
                .onHover { isHovered = $0 }
                .help(help ?? "")
        } else {
            HardwareSideButtonBody(
                edge: edge,
                length: length,
                isHovered: isHovered,
                isPressed: false)
                .onHover { isHovered = $0 }
        }
    }
}

// MARK: - Official Apple DeviceKit chrome

@MainActor
private enum OfficialAppleChromeImageCache {
    private static var chassisCache: [String: NSImage] = [:]
    private static var buttonCache: [String: NSImage] = [:]

    static func chassis(chrome: SimulatorOfficialAppleChrome, scale: CGFloat) -> NSImage? {
        let key = "\(chrome.compositePDFPath ?? chrome.slice?.topLeft ?? "")#\(chrome.canvasSize.width)x\(chrome.canvasSize.height)@\(scale)"
        if let cached = chassisCache[key] { return cached }
        guard let image = SimulatorAppleChromeRasterizer.chassisImage(chrome: chrome, scale: scale) else {
            return nil
        }
        chassisCache[key] = image
        return image
    }

    static func button(path: String, scale: CGFloat) -> NSImage? {
        let key = "\(path)@\(scale)"
        if let cached = buttonCache[key] { return cached }
        guard let image = SimulatorAppleChromeRasterizer.buttonImage(at: path, scale: scale) else {
            return nil
        }
        buttonCache[key] = image
        return image
    }
}

/// Official DeviceKit hardware button: hover uses the chrome rollover offset,
/// press swaps in the down art and holds the HID usage until mouse-up.
private struct OfficialAppleHardwareButton: View {
    let spec: SimulatorHardwareButtonSpec
    let origin: CGPoint
    let hoverOrigin: CGPoint
    let size: CGSize
    let help: String
    let normalImage: NSImage?
    let pressedImage: NSImage?
    let onPressChanged: (Bool) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        let point = isHovered || isPressed ? hoverOrigin : origin
        Image(nsImage: (isPressed ? pressedImage : nil) ?? normalImage ?? NSImage())
            .resizable()
            .interpolation(.high)
            .frame(width: max(8, size.width), height: max(8, size.height))
            .contentShape(Rectangle())
            .position(x: point.x + size.width * 0.5, y: point.y + size.height * 0.5)
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        onPressChanged(true)
                    }
                    .onEnded { _ in
                        guard isPressed else { return }
                        isPressed = false
                        onPressChanged(false)
                    }
            )
            .help(help)
            .accessibilityLabel(spec.accessibilityTitle)
            .accessibilityAddTraits(.isButton)
    }
}

/// Keeps side-button art on the bezel and out of the live display hole.
private struct OfficialAppleButtonBezelMask: View {
    let screenRect: CGRect

    var body: some View {
        Rectangle()
            .fill(Color.white)
            .overlay {
                Rectangle()
                    .fill(Color.black)
                    .frame(width: screenRect.width, height: screenRect.height)
                    .position(x: screenRect.midX, y: screenRect.midY)
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
    }
}

// MARK: - Minimal Floating Card View

private struct SimulatorSidebarView: View {
    @Bindable var model: SimulatorSidebarModel
    let liveDisplayController: SimulatorLiveDisplayController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isDropTargeted = false

    private var cardBackground: Color {
        Color(nsColor: PaneSurfaceView.canvasColor)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            previewStage
            if model.isActiveBooted {
                floatingActionBar
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardBackground, in: .rect(cornerRadius: PaneSurfaceView.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: PaneSurfaceView.radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: PaneSurfaceView.radius, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 6) {
            devicePicker
            Spacer(minLength: 4)
            GlassEffectContainer(spacing: 5) {
                HStack(spacing: 5) {
                    CortaCircularGlassButton(
                        symbol: "keyboard",
                        help: L10n.text(
                            model.isCapturingKeyboard
                                ? "simulator.sidebar.captureKeyboardActive"
                                : "simulator.sidebar.captureKeyboard"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11.5,
                        isActive: model.isCapturingKeyboard,
                        disabled: !model.isActiveBooted
                    ) {
                        model.onToggleKeyboardCapture?()
                    }
                    CortaCircularGlassButton(
                        symbol: "square.grid.2x2",
                        help: L10n.text("simulator.sidebar.apps"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11.5,
                        isActive: model.isShowingApps,
                        disabled: !model.isActiveBooted
                    ) {
                        model.isShowingDevicePicker = false
                        model.isShowingInspector = false
                        model.isShowingApps.toggle()
                    }
                    .popover(isPresented: $model.isShowingApps, arrowEdge: .bottom) {
                        if let udid = model.device?.udid {
                            SimulatorAppsPopover(
                                udid: udid,
                                isAndroid: AndroidEmulatorManager.isAndroidUDID(udid),
                                onLaunchedBundle: { bundleID in
                                    model.bundleId = bundleID
                                },
                                onToast: { message in
                                    model.onShowToast?(message)
                                },
                                onAfterChange: {
                                    model.onRefreshDevices?()
                                })
                        }
                    }
                    CortaCircularGlassButton(
                        symbol: "slider.horizontal.3",
                        help: L10n.text("simulator.sidebar.inspector"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 11.5,
                        isActive: model.isShowingInspector,
                        disabled: !model.isActiveBooted
                    ) {
                        model.isShowingDevicePicker = false
                        model.isShowingApps = false
                        model.isShowingInspector.toggle()
                    }
                    .popover(isPresented: $model.isShowingInspector, arrowEdge: .bottom) {
                        if let udid = model.device?.udid {
                            SimulatorInspectorPopover(
                                udid: udid,
                                isAndroid: AndroidEmulatorManager.isAndroidUDID(udid),
                                isSlowAnimationsEnabled: $model.isSlowAnimationsEnabled,
                                activeLocationID: $model.activeLocationID,
                                customLocationText: $model.customLocationText,
                                onToggleSlowAnimations: { enabled in
                                    model.onToggleSlowAnimations?(enabled)
                                },
                                onAfterChange: {
                                    model.onRefreshDevices?()
                                })
                        }
                    }
                    CortaCircularGlassButton(
                        symbol: "xmark",
                        help: L10n.text("common.close"),
                        size: CortaDesign.Metrics.circularButtonSmall,
                        iconSize: 10.5
                    ) {
                        model.onClose?(false)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var devicePicker: some View {
        Button {
            model.isShowingApps = false
            model.isShowingInspector = false
            model.isShowingDevicePicker.toggle()
        } label: {
            HStack(spacing: 4) {
                CortaStatusDot(state: statusDotState)
                Text(model.selectedDevice?.name ?? L10n.text("simulator.sidebar.chooseDevice"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .frame(height: CortaDesign.Metrics.circularButtonSmall)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .cortaInteractiveGlass(
            in: .capsule,
            opaque: reduceTransparency,
            increaseContrast: contrast == .increased)
        .popover(isPresented: $model.isShowingDevicePicker, arrowEdge: .bottom) {
            SimulatorDevicePickerPopover(
                devices: model.availableDevices,
                selectedDevice: model.selectedDevice,
                isActiveBooted: model.isActiveBooted,
                isLoading: model.isLoadingDevices,
                onSelect: { chosen in
                    model.isShowingDevicePicker = false
                    model.onSelectDevice?(chosen)
                },
                onCreate: {
                    model.isShowingDevicePicker = false
                    model.onCreateDevice?()
                },
                onRestart: {
                    model.isShowingDevicePicker = false
                    model.onRestartDevice?()
                },
                onShowInFinder: {
                    model.isShowingDevicePicker = false
                    model.onShowInFinder?()
                },
                onErase: {
                    model.isShowingDevicePicker = false
                    model.onEraseDevice?()
                },
                onDelete: {
                    model.isShowingDevicePicker = false
                    model.onDeleteSelectedDevice?()
                },
                onRefresh: {
                    model.onRefreshDevices?()
                })
        }
    }

    private var statusDotState: CortaStatusDot.State {
        if model.isBooting { return .booting }
        if model.device?.state == "Booted" { return .running }
        return .idle
    }

    private var portraitAspectSize: CGSize {
        let source: CGSize
        if model.hasLiveStream, model.liveSurfaceSize.width > 0, model.liveSurfaceSize.height > 0 {
            source = model.liveSurfaceSize
        } else {
            source = model.previewImage?.size ?? .zero
        }
        guard source.width > 0, source.height > 0 else { return .zero }
        return CGSize(width: min(source.width, source.height), height: max(source.width, source.height))
    }

    private var previewStage: some View {
        ZStack {
            if model.isAndroid, model.hasLiveStream || model.previewImage != nil {
                AndroidDeviceStage(model: model, liveDisplayController: liveDisplayController)
            } else if model.hasLiveStream || model.previewImage != nil {
                GeometryReader { proxy in
                    let cardHorizontalMargins = max(0, PaneSurfaceView.gap - PaneSurfaceView.margin) + PaneSurfaceView.margin
                    let stageHorizontalPadding: CGFloat = 24
                    let buttonAllowance: CGFloat = 16
                    let totalHorizontalOverhead = cardHorizontalMargins + stageHorizontalPadding + buttonAllowance

                    let portraitAvailW = max(80, min(proxy.size.width, model.portraitTargetWidth - totalHorizontalOverhead))
                    let landscapeAvailW = max(80, min(proxy.size.width, model.landscapeTargetWidth - totalHorizontalOverhead))
                    let availH = max(80, proxy.size.height - buttonAllowance)

                    let profile = model.chromeProfile
                    let basePortraitOuter: CGSize = {
                        if let chrome = profile.officialAppleChrome {
                            return fittedScreenSize(
                                for: chrome.canvasSize,
                                in: CGSize(width: portraitAvailW, height: availH))
                        }
                        return fittedScreenSize(
                            for: portraitAspectSize,
                            in: CGSize(width: portraitAvailW, height: availH))
                    }()
                    let shortEdge = min(basePortraitOuter.width, basePortraitOuter.height)
                    let bezel = max(5, shortEdge * profile.bezelRatio)
                    let screenWidth = max(40, basePortraitOuter.width - bezel * 2)
                    let screenHeight = max(40, basePortraitOuter.height - bezel * 2)
                    let screenShortEdge = min(screenWidth, screenHeight)
                    let screenRadius = screenShortEdge * profile.screenRadiusRatio
                    let fitScale: CGFloat = {
                        guard model.orientation.isLandscape,
                            basePortraitOuter.width > 0, basePortraitOuter.height > 0
                        else { return 1.0 }
                        return min(
                            landscapeAvailW / basePortraitOuter.height,
                            availH / basePortraitOuter.width)
                    }()

                    deviceMockup(
                        outerSizeHint: basePortraitOuter,
                        screenSize: CGSize(width: screenWidth, height: screenHeight),
                        screenRadius: screenRadius,
                        bezel: bezel,
                        profile: profile
                    )
                    .rotationEffect(.degrees(model.rotationDegrees))
                    .scaleEffect(fitScale)
                    .animation(.spring(response: 0.42, dampingFraction: 0.84), value: model.rotationDegrees)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else if model.isBooting {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.format(
                        "simulator.sidebar.booting",
                        model.selectedDevice?.name ?? L10n.text("simulator.sidebar.title")))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            } else if model.isActiveBooted {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("simulator.sidebar.waiting"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else {
                emptyState
            }

            if let toast = model.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.82), in: .capsule)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                .allowsHitTesting(false)
            }
            if isDropTargeted && model.isActiveBooted {
                RoundedRectangle(cornerRadius: CortaDesign.Radius.card, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .foregroundStyle(CortaDesign.Colors.accent)
                    .background(
                        CortaDesign.Colors.accent.opacity(0.08),
                        in: .rect(cornerRadius: CortaDesign.Radius.card, style: .continuous))
                    .overlay {
                        Label(
                            L10n.text(model.isAndroid ? "simulator.apps.dropOverlayAPK" : "simulator.apps.dropOverlay"),
                            systemImage: "arrow.down.app")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(CortaDesign.Colors.accent, in: .capsule)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.2), value: model.toastMessage)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleAppDrop(providers: providers)
        }
    }

    private func handleAppDrop(providers: [NSItemProvider]) -> Bool {
        guard model.isActiveBooted,
            let provider = providers.first(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            })
        else { return false }
        let expectedExtension = model.isAndroid ? "apk" : "app"
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
            guard let data,
                let url = URL(dataRepresentation: data, relativeTo: nil),
                url.pathExtension.lowercased() == expectedExtension
            else { return }
            Task { @MainActor in
                model.onDropAppBundle?(url)
            }
        }
        return true
    }

    private func fittedScreenSize(for imageSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0,
            containerSize.width > 0, containerSize.height > 0
        else { return .zero }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    @ViewBuilder
    private func deviceMockup(
        outerSizeHint: CGSize,
        screenSize: CGSize,
        screenRadius: CGFloat,
        bezel: CGFloat,
        profile: SimulatorDeviceChromeProfile
    ) -> some View {
        if let chrome = profile.officialAppleChrome,
            outerSizeHint.width > 0, outerSizeHint.height > 0,
            chrome.canvasSize.width > 0, chrome.canvasSize.height > 0
        {
            officialAppleMockup(outerSize: outerSizeHint, chrome: chrome, profile: profile)
        } else {
            let outerSize = CGSize(width: screenSize.width + bezel * 2, height: screenSize.height + bezel * 2)
            let outerRadius = screenRadius + bezel

            ZStack {
                ZStack {
                    if model.hasLiveStream {
                        SimulatorLiveDisplayView(controller: liveDisplayController)
                            .frame(width: screenSize.width, height: screenSize.height)
                    } else if let image = model.previewImage {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: screenSize.width, height: screenSize.height)
                    }

                    SimulatorTouchOverlayView(
                        screenSize: screenSize,
                        onTouch: model.onTouch)
                }
                .frame(width: screenSize.width, height: screenSize.height)
                .clipShape(RoundedRectangle(cornerRadius: screenRadius, style: .continuous))
                .padding(bezel)
                .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: outerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: outerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing),
                            lineWidth: 1)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 6)

                hardwareBezelButtons(
                    outerSize: outerSize,
                    screenSize: screenSize,
                    outerRadius: outerRadius,
                    profile: profile)
            }
            .frame(width: outerSize.width, height: outerSize.height)
        }
    }

    @ViewBuilder
    private func officialAppleMockup(
        outerSize: CGSize,
        chrome: SimulatorOfficialAppleChrome,
        profile: SimulatorDeviceChromeProfile
    ) -> some View {
        let scale = outerSize.width / chrome.canvasSize.width
        let displayRect = CGRect(
            x: chrome.screenRect.minX * scale,
            y: chrome.screenRect.minY * scale,
            width: chrome.screenRect.width * scale,
            height: chrome.screenRect.height * scale)
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2
        let chassis = OfficialAppleChromeImageCache.chassis(chrome: chrome, scale: backingScale)
        ZStack {
            ZStack {
                if model.hasLiveStream {
                    SimulatorLiveDisplayView(controller: liveDisplayController)
                        .frame(width: displayRect.width, height: displayRect.height)
                } else if let image = model.previewImage {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: displayRect.width, height: displayRect.height)
                }

                SimulatorTouchOverlayView(
                    screenSize: displayRect.size,
                    onTouch: model.onTouch)
            }
            .frame(width: displayRect.width, height: displayRect.height)
            .background(Color.black)
            // SwiftUI `.mask` snapshots NSViewRepresentable Metal layers, so
            // later IOSurface frames never reach the screen. Clip instead;
            // the chassis PDF already punches the display hole.
            .clipShape(
                RoundedRectangle(
                    cornerRadius: profile.screenCornerRadiusPoints * scale,
                    style: .continuous)
            )
            .position(x: displayRect.midX, y: displayRect.midY)

            if let chassis {
                Image(nsImage: chassis)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: outerSize.width, height: outerSize.height)
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 6)
                    .allowsHitTesting(false)
            }

            officialAppleButtons(
                outerSize: outerSize,
                scale: scale,
                profile: profile,
                onTop: false)
            .mask {
                OfficialAppleButtonBezelMask(screenRect: displayRect)
            }

            officialAppleButtons(
                outerSize: outerSize,
                scale: scale,
                profile: profile,
                onTop: true)
        }
        .frame(width: outerSize.width, height: outerSize.height)
    }

    private func officialAppleButtons(
        outerSize: CGSize,
        scale: CGFloat,
        profile: SimulatorDeviceChromeProfile,
        onTop: Bool
    ) -> some View {
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2
        return ZStack {
            ForEach(profile.buttons.filter { $0.drawsOnTop == onTop }) { spec in
                if let origin = spec.canvasOrigin, spec.imageSize.width > 0, spec.imageSize.height > 0 {
                    let hoverOrigin = spec.rolloverOrigin ?? origin
                    OfficialAppleHardwareButton(
                        spec: spec,
                        origin: CGPoint(x: origin.x * scale, y: origin.y * scale),
                        hoverOrigin: CGPoint(x: hoverOrigin.x * scale, y: hoverOrigin.y * scale),
                        size: CGSize(width: spec.imageSize.width * scale, height: spec.imageSize.height * scale),
                        help: localizedButtonHelp(for: spec),
                        normalImage: spec.imagePath.flatMap {
                            OfficialAppleChromeImageCache.button(path: $0, scale: backingScale)
                        },
                        pressedImage: spec.imageDownPath.flatMap {
                            OfficialAppleChromeImageCache.button(path: $0, scale: backingScale)
                        },
                        onPressChanged: { down in
                            model.onSetHIDButton?(spec.usagePage, spec.usage, down)
                        })
                }
            }
        }
        .frame(width: outerSize.width, height: outerSize.height)
    }

    /// Universal portrait-space bezel buttons placed along any edge directly
    /// from Apple's `DeviceKit` `chrome.json` metadata so both iPhone and iPad
    /// render and rotate with their authentic hardware controls.
    private func hardwareBezelButtons(
        outerSize: CGSize,
        screenSize: CGSize,
        outerRadius: CGFloat,
        profile: SimulatorDeviceChromeProfile
    ) -> some View {
        let ptScale = screenSize.width / max(1, profile.logicalScreenSize.width)

        return ZStack {
            ForEach(profile.buttons) { spec in
                let length = max(14, spec.lengthPoints * ptScale)
                let point = buttonPosition(
                    for: spec,
                    length: length,
                    ptScale: ptScale,
                    outerSize: outerSize,
                    outerRadius: outerRadius)
                HardwareSideButton(
                    edge: spec.edge,
                    length: length,
                    help: localizedButtonHelp(for: spec)
                ) {
                    model.onPressHIDButton?(spec.usagePage, spec.usage)
                }
                .position(point)
            }
        }
        .frame(width: outerSize.width, height: outerSize.height)
    }

    private func buttonPosition(
        for spec: SimulatorHardwareButtonSpec,
        length: CGFloat,
        ptScale: CGFloat,
        outerSize: CGSize,
        outerRadius: CGFloat
    ) -> CGPoint {
        let isHorizontal = spec.edge == .top || spec.edge == .bottom
        let span = isHorizontal ? outerSize.width : outerSize.height
        let rawCenter: CGFloat = switch spec.alignment {
        case .leading:
            spec.offsetPoints * ptScale + length * 0.5
        case .trailing:
            span + spec.offsetPoints * ptScale - length * 0.5
        case .center:
            span * 0.5 + spec.offsetPoints * ptScale
        }
        let minPos = outerRadius + length * 0.5 + 2
        let maxPos = span - outerRadius - length * 0.5 - 2
        let clamped = minPos <= maxPos ? min(max(rawCenter, minPos), maxPos) : span * 0.5

        return switch spec.edge {
        case .left: CGPoint(x: -5, y: clamped)
        case .right: CGPoint(x: outerSize.width + 5, y: clamped)
        case .top: CGPoint(x: clamped, y: -5)
        case .bottom: CGPoint(x: clamped, y: outerSize.height + 5)
        }
    }

    private func localizedButtonHelp(for spec: SimulatorHardwareButtonSpec) -> String {
        switch spec.id.lowercased() {
        case "power": L10n.text("simulator.sidebar.lock")
        case "volume-up": L10n.text("simulator.sidebar.volumeUp")
        case "volume-down": L10n.text("simulator.sidebar.volumeDown")
        case "action": L10n.text("simulator.sidebar.actionButton")
        case "mute": L10n.text("simulator.sidebar.muteSwitch")
        default: spec.accessibilityTitle
        }
    }

    /// DeviceHub-inspired Liquid Glass floating action bar: left pill
    /// (Back/Home/Recents or Home, Screenshot, Record) plus detached circular
    /// Rotate button (click rotates CW, Option-click CCW).
    private var floatingActionBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    if model.isAndroid {
                        actionBarIconButton(
                            symbol: "chevron.backward",
                            tint: .primary,
                            help: L10n.text("simulator.sidebar.back")
                        ) {
                            model.onPressBack?()
                        }
                        actionBarIconButton(
                            symbol: "circle",
                            tint: .primary,
                            help: L10n.text("simulator.sidebar.home")
                        ) {
                            model.onPressHome?()
                        }
                        actionBarIconButton(
                            symbol: "square.on.square",
                            tint: .primary,
                            help: L10n.text("simulator.sidebar.recents")
                        ) {
                            model.onPressRecents?()
                        }
                    } else {
                        actionBarIconButton(
                            symbol: "square.grid.3x3.fill",
                            tint: .primary,
                            help: L10n.text("simulator.sidebar.home")
                        ) {
                            model.onPressHome?()
                        }
                    }
                    actionBarIconButton(
                        symbol: "camera.viewfinder",
                        tint: .primary,
                        help: L10n.text("simulator.sidebar.screenshot")
                    ) {
                        model.onCaptureScreenshot?()
                    }
                    actionBarIconButton(
                        symbol: model.isRecording ? "stop.circle.fill" : "record.circle",
                        tint: model.isRecording ? CortaDesign.Colors.statusError : .primary,
                        help: model.isRecording
                            ? L10n.text("simulator.sidebar.recordStop")
                            : L10n.text("simulator.sidebar.recordStart")
                    ) {
                        model.onToggleRecording?()
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .cortaInteractiveGlass(
                    in: .capsule,
                    opaque: reduceTransparency,
                    increaseContrast: contrast == .increased)

                Button {
                    let direction: SimctlManager.RotationDirection =
                        NSEvent.modifierFlags.contains(.option) ? .left : .right
                    model.onRotate?(direction)
                } label: {
                    Image(systemName: "rectangle.portrait.rotate")
                        .font(.system(size: 13, weight: .medium))
                        .frame(
                            width: CortaDesign.Metrics.circularButtonRegular,
                            height: CortaDesign.Metrics.circularButtonRegular)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .cortaInteractiveGlass(
                    in: .circle,
                    opaque: reduceTransparency,
                    increaseContrast: contrast == .increased)
                .help(L10n.text("simulator.sidebar.rotate"))
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private func actionBarIconButton(
        symbol: String,
        tint: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 32, height: 26)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .help(help)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: model.chromeProfile.isTablet ? "ipad" : "iphone.gen3")
                .font(.system(size: 40, weight: .ultraLight))
                .foregroundStyle(.secondary.opacity(0.65))

            if let selected = model.selectedDevice {
                VStack(spacing: 3) {
                    Text(selected.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(selected.runtime)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Button {
                    model.onBootSelectedDevice?()
                } label: {
                    Label(L10n.text("simulator.sidebar.boot"), systemImage: "play.fill")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                }
                .cortaPrimaryGlassButton()
                .controlSize(.regular)
            } else {
                Text(L10n.text("simulator.sidebar.noDevices"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button(L10n.text("simulator.sidebar.refreshDevices")) {
                    model.onRefreshDevices?()
                }
                .cortaSecondaryGlassButton()
                .controlSize(.small)
                .disabled(model.isLoadingDevices)
            }
        }
        .padding(24)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if let error = model.hidError ?? model.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let bundleId = model.bundleId, !bundleId.isEmpty {
                Text(verbatim: bundleId)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if model.isActiveBooted {
                GlassEffectContainer(spacing: 8) {
                    Button(role: .destructive) {
                        model.onShutdownDevice?()
                    } label: {
                        Text(L10n.text("simulator.sidebar.shutdown"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .cortaSecondaryGlassButton()
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
    }
}
