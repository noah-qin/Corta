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

// MARK: - Minimal Floating Card View

struct SimulatorSidebarView: View {
    @Bindable var model: SimulatorSidebarModel
    let liveDisplayController: SimulatorLiveDisplayController
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.colorSchemeContrast) var contrast
    @State var isDropTargeted = false
    @State var magnifying = false
    @State private var textInput = ""
    @State private var textControls: SimulatorDeviceControls?
    @State private var narrow = true
    @State private var interactiveHost: URL?

    var canvasForeground: Color {
        PaneSurfaceView.isLightCanvas ? .black : .white
    }

    private var cardBackground: Color {
        Color(nsColor: model.canvasColor)
    }

    var body: some View {
        VStack(spacing: 0) {
            header.layoutPriority(1)
            connectionStatus.layoutPriority(1)
            previewStage
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
                .task {
                    interactiveHost = await Task.detached(priority: .utility) {
                        SimctlManager.interactiveHost()
                    }.value
                }
            if model.showsRecordingControl {
                floatingActionBar.layoutPriority(1)
            }
            footer.layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width < 350 } action: { narrow = $0 }
        .onChange(of: model.device?.udid) {
            model.isShowingTextInput = false
            model.zoom = 1
            textInput = ""
        }
        .background(cardBackground, in: .rect(cornerRadius: PaneSurfaceView.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: PaneSurfaceView.radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: PaneSurfaceView.radius, style: .continuous))
    }

    @ViewBuilder
    private var connectionStatus: some View {
        if model.isActiveBooted && (model.isPolling || model.isCapturingKeyboard) {
            HStack(spacing: 8) {
                if model.isPolling {
                    Button { model.onRetryStream?() } label: {
                        Label(L10n.text("simulator.preview.snapshot"), systemImage: "arrow.clockwise")
                    }
                    .help(L10n.text("simulator.preview.retry"))
                }
                if model.isCapturingKeyboard {
                    Button { model.onToggleKeyboardCapture?() } label: {
                        Label("⌃ Esc", systemImage: "keyboard")
                    }
                    .help(L10n.text("simulator.sidebar.captureKeyboardActive"))
                    .accessibilityLabel(L10n.text("simulator.sidebar.captureKeyboardActive"))
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 3)
        }
    }

    private var previewMenu: some View {
        let controls = model.deviceControls
        return Menu {
            if narrow {
                Button(L10n.text("simulator.sidebar.apps"), systemImage: "square.grid.2x2") {
                    model.isShowingApps = true
                }.disabled(!model.isActiveBooted)
                Button(L10n.text("simulator.sidebar.inspector"), systemImage: "slider.horizontal.3") {
                    model.isShowingInspector = true
                }.disabled(!model.isActiveBooted)
            }
            if !model.isAndroid, let host = interactiveHost {
                let name = host.lastPathComponent == "Simulator.app" ? "Simulator" : "Device Hub"
                Button(L10n.format("simulator.sidebar.openHost", name), systemImage: "arrow.up.forward.app") {
                    guard let target = controls.target, target == model.actionTarget else { return }
                    let id = target.udid
                    Task {
                        do {
                            try await SimctlManager.openInteractiveWindow(udid: id, host: host)
                        } catch {
                            if model.actionTarget == target { model.hidError = error.localizedDescription }
                        }
                    }
                }.disabled(!model.isActiveBooted)
            }
            Picker(L10n.text("simulator.preview.style"), selection: $model.frameStyle) {
                if !model.isDualScreenIOS {
                    if !model.isAndroid { Text("Device Hub").tag(SimulatorFrameStyle.native) }
                    Text(L10n.text("simulator.preview.compact")).tag(SimulatorFrameStyle.compact)
                }
                Text(L10n.text("simulator.preview.screen")).tag(SimulatorFrameStyle.screen)
                Text(L10n.text("simulator.preview.device")).tag(SimulatorFrameStyle.device)
            }
            Divider()
            Button(model.zoom == 1 ? "2×" : L10n.text("simulator.preview.fit"), systemImage: "magnifyingglass") {
                model.zoom = model.zoom == 1 ? 2 : 1
            }
            Button(L10n.text("simulator.preview.input"), systemImage: "text.cursor") {
                controls.perform(.input, on: model) {
                    textControls = controls
                    model.isShowingTextInput = true
                }
            }.disabled(!controls.allows(.input))
            if model.isAndroid {
                AndroidSidebarControls(model: model, controls: controls)
                    .disabled(!controls.allows(.display))
                Group {
                    Button(L10n.text("simulator.sidebar.lock")) { controls.press(.power, on: model) }
                    Button(L10n.text("simulator.sidebar.volumeUp")) { controls.press(.volumeUp, on: model) }
                    Button(L10n.text("simulator.sidebar.volumeDown")) { controls.press(.volumeDown, on: model) }
                }
                .disabled(!controls.allows(.input))
            }
            if model.isPolling {
                Button(L10n.text("simulator.preview.retry")) { model.onRetryStream?() }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
                .frame(width: CortaDesign.Metrics.target, height: CortaDesign.Metrics.target)
                .contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.text("simulator.preview.more"))
        .accessibilityLabel(L10n.text("simulator.preview.more"))
        .popover(isPresented: $model.isShowingTextInput) {
            VStack(alignment: .leading, spacing: 10) {
                TextField(L10n.text("simulator.preview.input"), text: $textInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { sendText() }
                Text(L10n.text("simulator.preview.clipboard")).font(.caption).foregroundStyle(.secondary)
                Button(L10n.text("common.paste")) { sendText() }
                    .cortaPrimaryGlassButton()
                    .disabled(textInput.isEmpty || textControls?.accepts(.input, current: controls) != true)
            }
            .frame(width: 230)
            .padding()
            .onDisappear { textInput = "" }
        }
    }

    private func sendText() {
        guard !textInput.isEmpty, textControls?.accepts(.input, current: model.deviceControls) == true else { return }
        model.onText?(textInput)
        textInput = ""
        model.isShowingTextInput = false
    }
}

extension SimulatorSidebarView {
    private var header: some View {
        headerControls
            .padding(.horizontal, CortaDesign.Spacing.row)
            .padding(.top, CortaDesign.Spacing.row)
            .padding(.bottom, 6)
    }

    private var headerControls: some View {
        HStack(spacing: 6) {
            devicePicker
            Spacer(minLength: 4)
            HStack(spacing: narrow ? 4 : 7) {
                CortaCircularGlassButton(
                    foreground: canvasForeground,
                    symbol: "keyboard",
                    help: L10n.text(
                        model.isCapturingKeyboard
                            ? "simulator.sidebar.captureKeyboardActive"
                            : "simulator.sidebar.captureKeyboard"),
                    size: CortaDesign.Metrics.circularButtonSmall,
                    iconSize: 11.5,
                    isActive: model.isCapturingKeyboard,
                    solidWhenActive: true,
                    disabled: !model.isActiveBooted
                ) {
                    model.onToggleKeyboardCapture?()
                }
                Group {
                    if narrow {
                        // Keep the menu's popover anchor without a glass surface or hit target.
                        Color.clear.frame(width: 0, height: 1).allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        CortaCircularGlassButton(
                            foreground: canvasForeground,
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
                    }
                }
                .popover(isPresented: $model.isShowingApps, arrowEdge: .bottom) {
                    if let target = model.actionTarget, let device = model.device {
                        SimulatorAppsPopover(
                            target: target,
                            deviceLabel: SimulatorAppInventory.label(for: device, among: model.availableDevices),
                            isCurrent: { model.actionTarget == target },
                            onLaunchedBundle: { bundleID in
                                model.bundleId = bundleID
                            },
                            onToast: { message in
                                model.onShowToast?(message)
                            },
                            onAfterChange: {
                                model.onRefreshDevices?()
                            })
                            .id(target)
                    }
                }
                Group {
                    if narrow {
                        // Keep the menu's popover anchor without a glass surface or hit target.
                        Color.clear.frame(width: 0, height: 1).allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        CortaCircularGlassButton(
                            foreground: canvasForeground,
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
                    }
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
                if !narrow && model.isActiveBooted && model.zoom > 1 {
                    Button { model.zoom = 1 } label: {
                        Text(verbatim: "\(Double(model.zoom).formatted(.number.precision(.fractionLength(0...2))))×")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .fixedSize()
                            .frame(height: CortaDesign.Metrics.circularButtonSmall)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("simulator.preview.fit"))
                    .accessibilityLabel(L10n.text("simulator.preview.fit"))
                }
                previewMenu
                CortaCircularGlassButton(
                    foreground: canvasForeground,
                    symbol: "xmark",
                    help: L10n.text("simulator.preview.hide"),
                    size: CortaDesign.Metrics.circularButtonSmall,
                    iconSize: 10.5
                ) {
                    model.onClose?(false)
                }
            }
            .fixedSize()
        }
    }

    private var devicePicker: some View {
        Button {
            model.isShowingApps = false
            model.isShowingInspector = false
            model.isShowingDevicePicker.toggle()
        } label: {
            HStack(spacing: 4) {
                CortaStatusDot(state: statusDotState)
                Text(model.selectedDevice?.name.replacingOccurrences(of: "_",
                    with: " ") ?? L10n.text("simulator.sidebar.chooseDevice"))
                    .truncationMode(.middle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(canvasForeground)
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
        .accessibilityValue(statusDescription)
        .help(model.selectedDevice.map { "\(statusDescription)\n\($0.name) · \($0.runtime)\n\($0.udid)" }
              ?? L10n.text("simulator.sidebar.chooseDevice"))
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

    private var statusDescription: String {
        guard let device = model.selectedDevice else { return L10n.text("simulator.sidebar.chooseDevice") }
        switch statusDotState {
        case .running: return L10n.text("simulator.picker.runningBadge")
        case .idle: return L10n.text("simulator.settings.stopped")
        case .booting:
            return model.isBooting
                ? L10n.format("simulator.sidebar.booting", device.name)
                : L10n.text("simulator.sidebar.waiting")
        }
    }

    private var statusDotState: CortaStatusDot.State {
        if model.isBooting { return .booting }
        if model.isPresenting || (model.isPolling && model.previewImage != nil) { return .running }
        if model.isActiveBooted { return .booting }
        return .idle
    }
}
