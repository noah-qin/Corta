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

extension SimulatorSidebarViewController {
    func setOrientation(
        _ target: SimctlManager.PhysicalOrientation,
        animated: Bool,
        animateSidebar: Bool? = nil,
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
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                    model.rotationDegrees = nextDegrees
                }
            } else {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    model.rotationDegrees = nextDegrees
                }
            }
        }
        let shouldAnimateSidebar = animateSidebar ?? animated
        if landscapeChanged || forceNotify {
            reportedLandscape = !model.usesNativeDuo && (target.isLandscape != naturalLandscape)
            onOrientationChanged?(reportedLandscape, shouldAnimateSidebar)
        }
    }

    static func canonicalDegrees(for orientation: SimctlManager.PhysicalOrientation) -> Double {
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

    func stopLiveStream(
        resetOrientation: Bool = true, animateSidebar: Bool = false, keepNativeDisplay: Bool = false
    ) {
        panelTask?.cancel()
        panelTask = nil
        geometryTask?.cancel()
        geometryTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        rotationTask?.cancel()
        rotationTask = nil
        firstFrameTask?.cancel()
        suspensionTask?.cancel()
        softPaused = false
        isSuspended = false
        if !keepNativeDisplay { model.nativeDisplayID = nil }
        inputSession.cancel()
        inputSession = SimulatorInputSession()
        hingeTask?.cancel()
        hingeTask = nil
        model.isChangingHinge = false
        retryTask?.cancel()
        retryTask = nil
        retryCount = 0
        streamEpoch = UUID()
        liveDisplayController.renderer.beginSession()
        screenStream?.stop()
        screenStream = nil
        model.activeIOSPanel = nil
        rotationGeneration &+= 1
        isRotatingLocally = false
        clearWaitingPlaceholder()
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
        if resetOrientation, reportedLandscape || model.orientation != .portrait || model.rotationDegrees != 0 {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                model.orientation = .portrait
                model.rotationDegrees = 0
            }
            reportedLandscape = false
            onOrientationChanged?(false, animateSidebar)
        }
    }

    func stopPolling() {
        model.isPolling = false
        refreshTimer?.invalidate()
        refreshTimer = nil
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
    }

    func startPolling() {
        guard canStream else { return }
        stopPolling()
        model.isPolling = true
        clearWaitingPlaceholder()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.capturePreviewNow()
            }
        }
        timer.tolerance = 0.15
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
