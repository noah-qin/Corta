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

extension SimulatorSidebarView {
    var previewStage: some View {
        ZStack {
            if let overlay = model.transitionOverlay {
                SimulatorSwitchOverlayView(state: overlay)
                    .id(overlay.id)
            } else if model.isPresenting || model.previewImage != nil {
                GeometryReader { proxy in
                    SimulatorScrollView(zoom: $model.zoom, magnifying: $magnifying, size: proxy.size) {
                        previewContent.id(model.device?.udid)
                            .environment(\.simulatorMagnifying, magnifying)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .onDisappear { magnifying = false }
                }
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
                if model.showsWaitingPlaceholder {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.text("simulator.sidebar.waiting"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .transition(.opacity)
                }
            } else {
                emptyState
                    .transition(.opacity)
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
                            .foregroundStyle(CortaActionInk(fill: CortaDesign.Colors.accent))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(CortaDesign.Colors.accent, in: .capsule)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: model.showsWaitingPlaceholder)
        .animation(.easeInOut(duration: 0.2), value: model.toastMessage)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleAppDrop(providers: providers)
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        if let udid = model.nativeDisplayID {
            SimulatorDeviceKitPreview(udid: udid, model: model)
                .id(model.nativeSession)
                .allowsHitTesting(!model.isLeavingNativeDisplay)
                .accessibilityHidden(model.isLeavingNativeDisplay)
        } else {
            SimulatorDeviceStage(model: model, liveDisplayController: liveDisplayController)
        }
    }

    func handleAppDrop(providers: [NSItemProvider]) -> Bool {
        guard let target = model.actionTarget, let provider = providers.first else { return false }
        // A drop installs immediately. Never let provider order choose the app.
        guard providers.count == 1 else {
            model.onShowToast?(L10n.format("simulator.apps.dropMultiple", target.isAndroid ? ".apk" : ".app"))
            return false
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, error in
            let payload = error == nil ? data : nil
            Task { @MainActor in
                model.receiveAppDrop(payload, target: target)
            }
        }
        return true
    }
}

extension SimulatorSidebarModel {
    func receiveAppDrop(_ data: Data?, target: SimulatorActionTarget) {
        guard actionTarget == target else { return }
        let expected = target.isAndroid ? "apk" : "app"
        guard let data, let url = URL(dataRepresentation: data, relativeTo: nil),
            url.isFileURL, url.pathExtension.lowercased() == expected else {
            onShowToast?(L10n.format("simulator.apps.dropInvalid", "." + expected))
            return
        }
        onDropAppBundle?(url, target)
    }
}

extension SimulatorSidebarView {
    /// DeviceHub-inspired Liquid Glass floating action bar: left pill
    /// (Back/Home/Recents or Home, Screenshot, Record) plus detached circular
    /// Rotate button (click rotates CW, Option-click CCW).
    var floatingActionBar: some View {
        let controls = model.deviceControls
        return GlassEffectContainer(spacing: 8) {
            SimulatorControlLayout {
                HStack(spacing: SimulatorControlLayout.buttonSpacing) {
                    Group {
                        if model.isAndroid {
                            inputButton("chevron.backward", "simulator.sidebar.back", controls, model.onPressBack)
                            inputButton("circle", "simulator.sidebar.home", controls, model.onPressHome)
                            inputButton("square.on.square", "simulator.sidebar.recents", controls, model.onPressRecents)
                        } else {
                            inputButton("square.grid.3x3.fill", "simulator.sidebar.home", controls, model.onPressHome)
                        }
                        inputButton("camera.viewfinder", "simulator.sidebar.screenshot", controls,
                                    model.onCaptureScreenshot)
                    }
                    .disabled(!controls.allows(.input))
                    recordingButton
                }
                .padding(.horizontal, SimulatorControlLayout.inset)
                .cortaInteractiveGlass(
                    in: .capsule,
                    opaque: reduceTransparency,
                    increaseContrast: contrast == .increased)

                HStack(spacing: 8) {
                    if model.isDualScreenIOS, model.frameStyle == .device, model.nativeDisplayID != nil,
                        let udid = model.device?.udid {
                        SimulatorDeviceKitActions(udid: udid, model: model) {
                            orientationButtons
                        }
                        .id(model.nativeSession)
                    } else {
                        orientationButtons
                    }
                }
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private func inputButton(
        _ symbol: String, _ key: String, _ controls: SimulatorDeviceControls, _ action: (() -> Void)?
    ) -> some View {
        actionBarIconButton(symbol: symbol, tint: .primary, help: L10n.text(key)) {
            controls.perform(.input, on: model) { action?() }
        }
    }

    private var recordingButton: some View {
        let target = model.recordingTarget
        let action = model.recordingAction
        return actionBarIconButton(
            symbol: action.symbol,
            tint: action == .stop ? CortaDesign.Colors.statusError : .primary,
            help: action.help,
            tooltip: model.recordingHelp
        ) {
            guard let target, target == model.recordingTarget, action == model.recordingAction else { return }
            model.onToggleRecording?()
        }
        .disabled(!action.isEnabled)
        .task(id: action) {
            if action == .stop { await model.observeAutomaticSave() }
        }
    }

    @ViewBuilder private var orientationButtons: some View {
        let controls = model.deviceControls
        if let hinge = controls.hingeAction {
            hingeButton(hinge, controls: controls).id(hinge.rawValue)
        }

        Button {
            let direction: SimctlManager.RotationDirection =
                NSEvent.modifierFlags.contains(.option) ? .left : .right
            controls.perform(.rotate, on: model) { model.onRotate?(direction) }
        } label: {
            Image(systemName: "rectangle.portrait.rotate")
                .font(.system(size: 13, weight: .medium))
                .frame(
                    width: CortaDesign.Metrics.circularButtonRegular,
                    height: CortaDesign.Metrics.circularButtonRegular)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .cortaInteractiveGlass(
            in: .circle,
            opaque: reduceTransparency,
            increaseContrast: contrast == .increased)
        .disabled(!controls.allows(.rotate))
        .accessibilityLabel(L10n.text("simulator.sidebar.rotate"))
        .help(L10n.text("simulator.sidebar.rotate"))
    }

    private func hingeButton(_ action: SimulatorHingeAction, controls: SimulatorDeviceControls) -> some View {
        let title = L10n.text(action == .unfold ? "simulator.sidebar.unfold" : "simulator.sidebar.fold")
        return Button {
            controls.toggleHinge(on: model, action: action)
        } label: {
            HStack(spacing: 5) {
                if model.waitingForDisplay {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: action == .unfold ? "book" : "book.closed")
                }
                Text(title).fixedSize()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(canvasForeground)
            .padding(.horizontal, 11)
            .frame(height: CortaDesign.Metrics.circularButtonRegular)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .cortaInteractiveGlass(in: .capsule, opaque: reduceTransparency, increaseContrast: contrast == .increased)
        .disabled(!controls.allows(.hinge))
        .accessibilityLabel(title)
        .accessibilityIdentifier("simulator.toggleHinge")
        .help(title)
    }

    private func actionBarIconButton(
        symbol: String,
        tint: Color,
        help: String,
        tooltip: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: CortaDesign.Metrics.circularButtonRegular,
                       height: CortaDesign.Metrics.circularButtonRegular)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .help(tooltip ?? help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private var emptyState: some View {
        let icon = model.chromeProfile.isTablet ? "ipad" : "iphone.gen3"
        if let selected = model.selectedDevice {
            CortaEmptyState(symbol: icon, title: selected.name, message: selected.runtime) {
                Button {
                    model.onBootSelectedDevice?()
                } label: {
                    Label(L10n.text("simulator.sidebar.boot"), systemImage: "play.fill")
                }
                .cortaPrimaryGlassButton()
            }
        } else {
            CortaEmptyState(symbol: icon, message: L10n.text("simulator.sidebar.noDevices")) {
                Button(L10n.text("simulator.sidebar.createDevice")) { model.onCreateDevice?() }
                    .cortaPrimaryGlassButton()
                Button(L10n.text("simulator.sidebar.refreshDevices")) { model.onRefreshDevices?() }
                    .cortaSecondaryGlassButton()
            }
            .disabled(model.isLoadingDevices)
        }
    }

    var footer: some View {
        VStack(spacing: 6) {
            if let issue = model.actionIssue ?? model.recordingRecoveryIssue {
                SimulatorSidebarNotice(issue: issue, model: model)
                    .id(issue.details)
            } else if let error = model.hidError ?? model.lastError {
                SimulatorSidebarNotice(issue: SimulatorIssue(error), model: model)
                    .id(error)
            } else if let bundleId = model.bundleId, !bundleId.isEmpty {
                Text(verbatim: bundleId)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let target = model.actionTarget {
                GlassEffectContainer(spacing: 8) {
                    Button(role: .destructive) {
                        guard model.actionTarget == target, model.canShutdownDevice else { return }
                        model.onShutdownDevice?()
                    } label: {
                        Text(L10n.text("simulator.sidebar.shutdown"))
                            .foregroundStyle(canvasForeground)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .cortaSecondaryGlassButton()
                    .help(L10n.text("simulator.sidebar.shutdownHelp"))
                    .accessibilityHint(L10n.text("simulator.sidebar.shutdownHelp"))
                    .disabled(!model.canShutdownDevice)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
    }
}
