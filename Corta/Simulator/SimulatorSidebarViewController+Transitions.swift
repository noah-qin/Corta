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
    func beginDeviceSwitchTransition(toBooted: Bool) {
        if !isPanelOpen || toBooted || model.frameStyle != .compact || model.zoom != 1
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clearTransitionOverlay()
            return
        }
        let outgoing: SimulatorStageTransitionSnapshot?
        if model.hasLiveStream || model.previewImage != nil,
            let image = liveDisplayController.captureCurrentSnapshotImage() ?? model.previewImage
        {
            let surfaceSize = (model.hasLiveStream
                && model.liveSurfaceSize.width > 0 && model.liveSurfaceSize.height > 0)
                ? model.liveSurfaceSize
                : image.size
            outgoing = SimulatorStageTransitionSnapshot(
                image: image,
                surfaceSize: surfaceSize,
                chromeProfile: model.chromeProfile,
                orientation: model.orientation,
                rotationDegrees: model.hasLiveStream ? model.rotationDegrees : 0,
                isAndroid: model.isAndroid)
        } else {
            outgoing = nil
        }

        if outgoing == nil && !toBooted {
            clearTransitionOverlay()
            return
        }

        queuedIncomingSnapshot = nil
        pendingIncomingBlurTransition = toBooted
        isOutgoingBeatFinished = (outgoing == nil)
        let state = SimulatorStageTransitionState(
            outgoing: outgoing,
            incoming: nil)
        transitionOverlayTask?.cancel()
        model.transitionOverlay = state

        if outgoing != nil {
            scheduleOutgoingTransition(state, toBooted: toBooted)
        } else {
            scheduleOverlayDismissal(for: state.id, afterMs: 480)
        }
    }

    private func scheduleOutgoingTransition(_ state: SimulatorStageTransitionState, toBooted: Bool) {
        // Beat 1: let the outgoing device blur completely out before Beat 2 starts
        // so differently shaped devices never overlap into ghosting.
        transitionOverlayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(105))
            guard let self, !Task.isCancelled, var cleared = self.model.transitionOverlay,
                cleared.id == state.id
            else { return }
            if !toBooted {
                self.isOutgoingBeatFinished = true
                self.model.transitionOverlay = nil
                return
            }
            cleared.outgoing = nil
            self.model.transitionOverlay = cleared
            guard !Task.isCancelled, var current = self.model.transitionOverlay,
                current.id == state.id
            else { return }
            self.isOutgoingBeatFinished = true
            if let incoming = self.queuedIncomingSnapshot {
                self.queuedIncomingSnapshot = nil
                current.incoming = incoming
                self.model.transitionOverlay = current
                self.scheduleOverlayDismissal(for: current.id, afterMs: 145)
            } else {
                self.scheduleOverlayDismissal(for: current.id, afterMs: 400)
            }
        }
    }

    func attachIncomingTransitionSnapshotIfNeeded(surfaceSize: CGSize) {
        guard pendingIncomingBlurTransition else { return }
        pendingIncomingBlurTransition = false
        guard let image = liveDisplayController.captureCurrentSnapshotImage() else {
            clearTransitionOverlay()
            return
        }
        let resolvedSize = (surfaceSize.width > 0 && surfaceSize.height > 0) ? surfaceSize : image.size
        let incoming = SimulatorStageTransitionSnapshot(
            image: image,
            surfaceSize: resolvedSize,
            chromeProfile: model.chromeProfile,
            orientation: model.orientation,
            rotationDegrees: model.rotationDegrees,
            isAndroid: model.isAndroid)
        if !isOutgoingBeatFinished {
            queuedIncomingSnapshot = incoming
            return
        }
        let stateID: UUID
        if var state = model.transitionOverlay {
            state.outgoing = nil
            state.incoming = incoming
            stateID = state.id
            model.transitionOverlay = state
        } else {
            let state = SimulatorStageTransitionState(
                outgoing: nil,
                incoming: incoming)
            stateID = state.id
            model.transitionOverlay = state
        }
        scheduleOverlayDismissal(for: stateID, afterMs: 145)
    }

    private func scheduleOverlayDismissal(for stateID: UUID, afterMs: Int) {
        transitionOverlayTask?.cancel()
        transitionOverlayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(afterMs))
            guard let self, !Task.isCancelled else { return }
            if self.model.transitionOverlay?.id == stateID {
                self.model.transitionOverlay = nil
            }
        }
    }

    func clearTransitionOverlay() {
        transitionOverlayTask?.cancel()
        transitionOverlayTask = nil
        pendingIncomingBlurTransition = false
        queuedIncomingSnapshot = nil
        isOutgoingBeatFinished = true
        if model.transitionOverlay != nil {
            model.transitionOverlay = nil
        }
    }

    func clearWaitingPlaceholder() {
        waitingPlaceholderTask?.cancel()
        waitingPlaceholderTask = nil
        if model.showsWaitingPlaceholder {
            model.showsWaitingPlaceholder = false
        }
    }

    func retryStream() {
        guard canStream, model.isActiveBooted, let udid = model.device?.udid else { return }
        stopLiveStream(resetOrientation: false)
        stopPolling()
        startLiveStream(for: udid)
    }

    func fallBackToSnapshots() {
        guard canStream, model.isActiveBooted else { return }
        let attempt = retryCount
        stopLiveStream(resetOrientation: false)
        startPolling()
        capturePreviewNow()
        guard attempt < 4 else { return }
        retryCount = attempt + 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2 << attempt))
            guard !Task.isCancelled, let self, self.model.isPolling else { return }
            self.retryTask = nil
            self.retryStream()
            self.retryCount = attempt + 1
        }
    }
}
