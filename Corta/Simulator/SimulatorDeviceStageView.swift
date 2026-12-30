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

import CortaIPC
import SwiftUI

/// Unified simulator preview stage shared by iOS (including multi-display
/// foldables like iPhone Duo, iPhone Air, and iPad) and Android.
struct SimulatorDeviceStage: View {
    @Bindable var model: SimulatorSidebarModel
    let liveDisplayController: SimulatorLiveDisplayController
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func resolvedStyle(_ style: SimulatorFrameStyle, display: SimulatorDisplaySpec,
                              android: Bool) -> SimulatorFrameStyle {
        guard !android, style == .device else { return style }
        return display.shell.flatMap { SimulatorShellImages.image($0) } == nil ? .compact : .device
    }

    var body: some View {
        GeometryReader { proxy in
            let profile = model.chromeProfile
            let surfaceSize = activeSurfaceSize
            let display = profile.display(matching: surfaceSize)
            let isTurned = model.hasLiveStream && !model.isAndroid && model.orientation.isLandscape
            let style = Self.resolvedStyle(model.frameStyle, display: display, android: model.isAndroid)
            let layout = SimulatorDeviceStageLayout(
                panelAspectSize: panelAspectSize(surfaceSize: surfaceSize, display: display),
                availableSize: proxy.size,
                isTurned: isTurned,
                isAndroid: model.isAndroid,
                isTablet: profile.isTablet,
                display: display,
                androidCornerRadiiPixels: profile.androidCornerRadiiPixels,
                androidPanelSize: profile.androidPanelSize, style: style, backingScale: displayScale)
            let rotationDegrees = model.hasLiveStream && !model.isAndroid ? model.rotationDegrees : 0
            let turn = model.isAndroid && model.hasLiveStream && !reduceMotion
                ? model.androidTurnDegrees : rotationDegrees
            let pixels = previewPixels(layout)

            deviceMockup(layout: layout, display: display, pixels: pixels)
                .animation(nil, value: layout)
                .animation(nil, value: rotationDegrees)
                .modifier(SimulatorPreviewTurn(
                    angle: turn, destination: turn, device: layout.outerSize,
                    viewport: proxy.size, rotatesSurface: !model.isAndroid))
                .position(layout.center)
                .onChange(of: pixels, initial: true) {
                    if model.isAndroid {
                        model.onAndroidDisplaySize?(pixels)
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func previewPixels(_ layout: SimulatorDeviceStageLayout) -> CGSize {
        let native = model.isAndroid
            ? model.androidDisplay.folded?.size ?? model.androidDisplay.modeSize ?? model.chromeProfile.androidPanelSize
            : model.liveSurfaceSize
        let zoom = layout.previewZoom(model.zoom, backingScale: displayScale, panel: native)
        let pixels = layout.pixelSize(scale: displayScale * zoom)
        // A rounded short edge can otherwise miss the panel by a pixel
        // when magnification reaches native resolution.
        if !model.isAndroid, model.hasLiveStream, model.zoom > 1,
           native.width > 0, native.height > 0, pixels.height >= max(native.width, native.height) {
            return CGSize(width: min(native.width, native.height), height: max(native.width, native.height))
        }
        return pixels
    }

    static func shouldDownsample(source: CGSize, output: CGSize, powerSaver: Bool) -> Bool {
        guard !powerSaver, output.width >= 1, output.height >= 1 else { return false }
        return source.width > output.width || source.height > output.height
    }

    private var activeSurfaceSize: CGSize {
        if model.hasLiveStream, model.liveSurfaceSize.width > 0, model.liveSurfaceSize.height > 0 {
            return model.liveSurfaceSize
        }
        if let image = model.previewImage, image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        if model.isAndroid,
            model.chromeProfile.androidPanelSize.width > 0,
            model.chromeProfile.androidPanelSize.height > 0
        {
            return model.chromeProfile.androidPanelSize
        }
        return model.chromeProfile.logicalScreenSize
    }

    func panelAspectSize(surfaceSize: CGSize, display: SimulatorDisplaySpec) -> CGSize {
        guard surfaceSize.width > 0, surfaceSize.height > 0 else {
            return display.logicalSize
        }
        if !model.hasLiveStream && !model.isAndroid {
            // simctl has already turned the screenshot into display coordinates.
            return surfaceSize
        }
        if model.isAndroid {
            // ImageFormat.rotation is already applied to streamScreenshot pixels.
            return surfaceSize
        }
        // iOS frames rotate in concert with the portrait-space chrome and buttons.
        return CGSize(
            width: min(surfaceSize.width, surfaceSize.height),
            height: max(surfaceSize.width, surfaceSize.height))
    }

    private func deviceMockup(
        layout: SimulatorDeviceStageLayout,
        display: SimulatorDisplaySpec,
        pixels: CGSize
    ) -> some View {
        let android = AndroidStageFrame(model: model, layout: layout)
        let asset = model.frameStyle == .device && !model.isAndroid && !model.isDualScreenIOS ? display.shell : nil
        let shell = asset.flatMap { SimulatorShellImages.image($0) }
        return ZStack {
            if let android {
                android.background
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if let asset, let shell {
                let scale = layout.screenSize.width / asset.screen.width
                Image(nsImage: shell)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: asset.size.width * scale, height: asset.size.height * scale)
                    .offset(x: (asset.size.width / 2 - asset.screen.midX) * scale,
                            y: (asset.size.height / 2 - asset.screen.midY) * scale)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            displaySurface(layout, pixels: pixels, hasShell: shell != nil || android != nil,
                           android: android)
            if let android {
                android.foreground.allowsHitTesting(false).accessibilityHidden(true)
            }

            // Sit above the thin bezel so bottom-edge Home swipes work even
            // when a drag starts on the bezel right below the screen.
            if model.isAndroid, let id = model.device?.udid {
                AndroidPointerView(udid: id, model: model)
                    .frame(width: layout.screenSize.width, height: layout.screenSize.height)
            } else {
                SimulatorTouchOverlayView(
                    screenSize: layout.screenSize,
                    bezelPadding: layout.bezel,
                    onTouch: model.onTouch)
            }

            if let android {
                androidButtons(android)
                    .frame(width: android.outer.width, height: android.outer.height)
                    .rotationEffect(.degrees(android.degrees))
            }
            if layout.hasHardwareButtons {
                hardwareBezelButtons(layout: layout, display: display, shell: shell == nil ? nil : asset)
            }
        }
        .frame(width: layout.outerSize.width, height: layout.outerSize.height)
    }

    private func displaySurface(
        _ layout: SimulatorDeviceStageLayout, pixels: CGSize, hasShell: Bool, android: AndroidStageFrame?
    ) -> some View {
        let radii = android?.screenClipRadii ?? layout.screenCornerRadii
        let screenShape = Self.screenShape(radii)
        let outerShape = Self.screenShape(layout.outerCornerRadii)

        return ZStack {
            if model.hasLiveStream {
                SimulatorLiveDisplayView(
                    controller: liveDisplayController, pixelSize: pixels,
                    usesHighQualityScaling: Self.shouldDownsample(
                        source: model.liveSurfaceSize, output: pixels,
                        powerSaver: model.isAndroid &&
                            ConfigurationStore.shared.configuration.androidPerformance == .powerSaver))
                    .frame(width: layout.screenSize.width, height: layout.screenSize.height)
                    .allowsHitTesting(false)
            } else if let image = model.previewImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: layout.screenSize.width, height: layout.screenSize.height)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height)
        .background(Color.black)
        // SwiftUI `.mask` snapshots NSViewRepresentable Metal layers, so
        // later IOSurface frames never reach the screen. Always clip.
        .clipShape(screenShape)
        .background {
            if android?.skin != nil {
                // One backing pixel seals the antialiased edge against
                // the rim without scaling the guest or its touch target.
                screenShape.fill(.black).padding(-1 / displayScale)
            }
        }
        .padding(layout.bezel)
        .background(
            LinearGradient(
                colors: [Color(white: 0.115), Color(white: 0.075)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing).opacity(!hasShell && layout.bezel > 0 ? 1 : 0),
            in: outerShape)
        .overlay {
            outerShape
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    lineWidth: 1)
                .opacity(!hasShell && layout.bezel > 0 ? 1 : 0)
        }
    }

    private static func screenShape(_ radii: SimulatorCornerRadii) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: radii.topLeading, bottomLeadingRadius: radii.bottomLeading,
            bottomTrailingRadius: radii.bottomTrailing, topTrailingRadius: radii.topTrailing,
            style: .continuous)
    }

    private func androidButtons(_ android: AndroidStageFrame) -> some View {
        let keys: [AndroidEmulatorManager.HardwareKey] = [.power, .volumeUp, .volumeDown]
        let labels = ["simulator.sidebar.lock", "simulator.sidebar.volumeUp", "simulator.sidebar.volumeDown"]
        let height = android.outer.height
        let length = min(54, height * 0.058)
        let x = android.outer.width + (android.skin == nil ? 4.5 : 0)
        return ForEach(keys.indices, id: \.self) { index in
            let label = L10n.text(labels[index])
            HardwareSideButton(edge: .right, length: length, help: label, embedded: android.skin != nil) { down in
                model.onAndroidKey?(keys[index], down ? .down : .up)
            }
            .position(x: x, y: height * [0.29, 0.39, 0.458][index])
            .accessibilityLabel(label)
        }
    }

    private func hardwareBezelButtons(
        layout: SimulatorDeviceStageLayout,
        display: SimulatorDisplaySpec,
        shell: SimulatorShellAsset?
    ) -> some View {
        let ptScale = min(layout.screenSize.width, layout.screenSize.height)
            / max(1, min(display.logicalSize.width, display.logicalSize.height))

        return ZStack {
            ForEach(display.buttons) { spec in
                let length = max(14, spec.lengthPoints * ptScale)
                let point = layout.buttonPosition(for: spec, length: length, ptScale: ptScale, shell: shell)
                HardwareSideButton(
                    edge: spec.edge,
                    length: length,
                    help: localizedButtonHelp(for: spec)
                ) { down in
                    model.onSetHIDButton?(spec.usagePage, spec.usage, down)
                }
                .accessibilityLabel(spec.accessibilityTitle)
                .position(point)
            }
        }
        .frame(width: layout.outerSize.width, height: layout.outerSize.height)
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
}

// MARK: - Pop-Out Hardware Bezel Button

private struct HardwareSideButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) var colorScheme
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let isHovered: Bool
    let isPressed: Bool
    let embedded: Bool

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

    var alignment: Alignment {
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
                .fill(embedded && !isHovered && !isPressed ? Color.clear : fillColor)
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
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: isHovered)
        .animation(reduceMotion ? nil : .spring(response: 0.14, dampingFraction: 0.8), value: isPressed)
    }
}

/// Isolated hardware bezel button that pops outward smoothly on hover and
/// depresses while held down so long-presses work along any device edge.
private struct HardwareSideButton: View {
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let help: String?
    var embedded = false
    let onPressChanged: (Bool) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        HardwareSideButtonBody(
            edge: edge,
            length: length,
            isHovered: isHovered,
            isPressed: isPressed,
            embedded: embedded)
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
            .onDisappear {
                if isPressed {
                    isPressed = false
                    onPressChanged(false)
                }
            }
            .help(help ?? "")
            .accessibilityLabel(help ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                guard !isPressed else { return }
                onPressChanged(true)
                onPressChanged(false)
            }
    }
}
