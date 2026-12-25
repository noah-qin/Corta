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

import SwiftUI

/// Pure, 1:1 Retina layout math for the unified procedural simulator bezel.
/// Never applies a post-layout `scaleEffect`, so the embedded `CAMetalLayer`
/// always allocates drawables at the exact on-screen physical pixel size.
nonisolated struct SimulatorDeviceStageLayout: Sendable, Equatable {
    let screenSize: CGSize
    let bezel: CGFloat
    let outerSize: CGSize
    let screenCornerRadii: SimulatorCornerRadii
    let outerCornerRadii: SimulatorCornerRadii
    let hasHardwareButtons: Bool
    let edgePadding: CGFloat

    init(
        panelAspectSize: CGSize,
        availableSize: CGSize,
        isTurned: Bool,
        isAndroid: Bool,
        isTablet: Bool,
        display: SimulatorDisplaySpec,
        androidCornerRadiiPixels: SimulatorCornerRadii? = nil,
        androidPanelSize: CGSize = .zero
    ) {
        let hasButtons = !isAndroid && !display.buttons.isEmpty
        let padding: CGFloat = hasButtons ? 10 : 6
        let availW = max(80, availableSize.width - padding * 2)
        let availH = max(80, availableSize.height - padding * 2)
        let targetBox = isTurned
            ? CGSize(width: availH, height: availW)
            : CGSize(width: availW, height: availH)

        let aspect = Self.normalizedAspectSize(panelAspectSize, fallback: display.logicalSize)
        let ratio: CGFloat = isAndroid ? (isTablet ? 0.024 : 0.028) : display.bezelRatio

        let prelim = Self.fitted(aspect, in: targetBox)
        var bezelWidth = max(5, min(prelim.width, prelim.height) * ratio).rounded()
        var fittedScreen = Self.fitted(
            aspect,
            in: CGSize(
                width: max(40, targetBox.width - bezelWidth * 2),
                height: max(40, targetBox.height - bezelWidth * 2)))

        bezelWidth = max(5, min(fittedScreen.width, fittedScreen.height) * ratio).rounded()
        if fittedScreen.width + bezelWidth * 2 > targetBox.width
            || fittedScreen.height + bezelWidth * 2 > targetBox.height
        {
            fittedScreen = Self.fitted(
                aspect,
                in: CGSize(
                    width: max(40, targetBox.width - bezelWidth * 2),
                    height: max(40, targetBox.height - bezelWidth * 2)))
        }

        let screenShort = min(fittedScreen.width, fittedScreen.height)
        let screenRadii: SimulatorCornerRadii
        if isAndroid {
            if let pixelRadii = androidCornerRadiiPixels, !pixelRadii.isZero {
                let sourcePanel = androidPanelSize.width > 0 && androidPanelSize.height > 0
                    ? androidPanelSize
                    : aspect
                let panelShort = max(1, min(sourcePanel.width, sourcePanel.height))
                // Android's DisplayShape squircle (type=2) matches SwiftUI's
                // continuous rounded rect at ~1.12x the reported corner radius.
                let pxScale = (screenShort / panelShort) * 1.12
                screenRadii = pixelRadii.scaled(by: pxScale, maxRadius: screenShort * 0.25)
            } else {
                let modernRadius = isTablet
                    ? min(18, screenShort * 0.036)
                    : min(21, screenShort * 0.065)
                screenRadii = .uniform(modernRadius)
            }
        } else {
            let logicalShort = max(1, min(display.logicalSize.width, display.logicalSize.height))
            let ptScale = screenShort / logicalShort
            screenRadii = display.cornerRadii.scaled(by: ptScale, maxRadius: screenShort * 0.25)
        }

        self.screenSize = fittedScreen
        self.bezel = bezelWidth
        self.outerSize = CGSize(
            width: fittedScreen.width + bezelWidth * 2,
            height: fittedScreen.height + bezelWidth * 2)
        self.screenCornerRadii = screenRadii
        self.outerCornerRadii = screenRadii.inset(by: bezelWidth)
        self.hasHardwareButtons = hasButtons
        self.edgePadding = padding
    }

    func buttonPosition(
        for spec: SimulatorHardwareButtonSpec,
        length: CGFloat,
        ptScale: CGFloat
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

        let (leadingRadius, trailingRadius): (CGFloat, CGFloat) = switch spec.edge {
        case .left: (outerCornerRadii.topLeading, outerCornerRadii.bottomLeading)
        case .right: (outerCornerRadii.topTrailing, outerCornerRadii.bottomTrailing)
        case .top: (outerCornerRadii.topLeading, outerCornerRadii.topTrailing)
        case .bottom: (outerCornerRadii.bottomLeading, outerCornerRadii.bottomTrailing)
        }
        let minPos = leadingRadius + length * 0.5 + 2
        let maxPos = span - trailingRadius - length * 0.5 - 2
        let clamped = minPos <= maxPos ? min(max(rawCenter, minPos), maxPos) : span * 0.5

        return switch spec.edge {
        case .left: CGPoint(x: -5, y: clamped)
        case .right: CGPoint(x: outerSize.width + 5, y: clamped)
        case .top: CGPoint(x: clamped, y: -5)
        case .bottom: CGPoint(x: clamped, y: outerSize.height + 5)
        }
    }

    private static func normalizedAspectSize(_ candidate: CGSize, fallback: CGSize) -> CGSize {
        if candidate.width > 0, candidate.height > 0 {
            return candidate
        }
        if fallback.width > 0, fallback.height > 0 {
            return fallback
        }
        return CGSize(width: 402, height: 874)
    }

    private static func fitted(_ content: CGSize, in container: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0,
            container.width > 0, container.height > 0
        else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        return CGSize(width: content.width * scale, height: content.height * scale)
    }
}

/// Immutable visual snapshot of a simulator chassis/screen used for
/// pure-SwiftUI Gaussian blur dissolves when switching devices.
struct SimulatorStageTransitionSnapshot: Identifiable {
    let id = UUID()
    let image: NSImage
    let surfaceSize: CGSize
    let chromeProfile: SimulatorDeviceChromeProfile
    let orientation: SimctlManager.PhysicalOrientation
    let rotationDegrees: Double
    let isAndroid: Bool
}

struct SimulatorStageTransitionState: Identifiable {
    let id = UUID()
    var outgoing: SimulatorStageTransitionSnapshot?
    var incoming: SimulatorStageTransitionSnapshot?
}

/// Pure-SwiftUI transition view rendering either the departing or arriving
/// snapshot so the live `CAMetalLayer` is never mounted until the blur
/// dissolve completes (preventing `NSView` bleed-through and ghosting).
struct SimulatorSwitchOverlayView: View {
    let state: SimulatorStageTransitionState

    var body: some View {
        ZStack {
            if let outgoing = state.outgoing {
                SimulatorTransitionStageView(snapshot: outgoing, direction: .outgoing)
                    .id(outgoing.id)
            }
            if let incoming = state.incoming {
                SimulatorTransitionStageView(snapshot: incoming, direction: .incoming)
                    .id(incoming.id)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Pure-SwiftUI representation of a departing or arriving device that smoothly
/// blurs and dissolves without ever touching the live `CAMetalLayer`.
struct SimulatorTransitionStageView: View {
    enum Direction {
        case outgoing
        case incoming
    }

    let snapshot: SimulatorStageTransitionSnapshot
    let direction: Direction
    @Environment(\.colorScheme) private var colorScheme
    @State private var animated = false

    private var opacity: Double {
        switch direction {
        case .outgoing: animated ? 0 : 1
        case .incoming: animated ? 1 : 0
        }
    }

    private var scale: CGFloat {
        switch direction {
        case .outgoing: animated ? 0.96 : 1.0
        case .incoming: animated ? 1.0 : 0.97
        }
    }

    private var blurRadius: CGFloat {
        switch direction {
        case .outgoing: animated ? 12 : 0
        case .incoming: animated ? 0 : 12
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let profile = snapshot.chromeProfile
            let surfaceSize = snapshot.surfaceSize
            let display = profile.display(matching: surfaceSize)
            let isTurned = snapshot.orientation.isLandscape
            let panelAspect = snapshot.isAndroid
                ? surfaceSize
                : CGSize(
                    width: min(surfaceSize.width, surfaceSize.height),
                    height: max(surfaceSize.width, surfaceSize.height))
            let layout = SimulatorDeviceStageLayout(
                panelAspectSize: panelAspect,
                availableSize: proxy.size,
                isTurned: isTurned,
                isAndroid: snapshot.isAndroid,
                isTablet: profile.isTablet,
                display: display,
                androidCornerRadiiPixels: profile.androidCornerRadiiPixels,
                androidPanelSize: profile.androidPanelSize)
            let screenShape = UnevenRoundedRectangle(
                topLeadingRadius: layout.screenCornerRadii.topLeading,
                bottomLeadingRadius: layout.screenCornerRadii.bottomLeading,
                bottomTrailingRadius: layout.screenCornerRadii.bottomTrailing,
                topTrailingRadius: layout.screenCornerRadii.topTrailing,
                style: .continuous)
            let outerShape = UnevenRoundedRectangle(
                topLeadingRadius: layout.outerCornerRadii.topLeading,
                bottomLeadingRadius: layout.outerCornerRadii.bottomLeading,
                bottomTrailingRadius: layout.outerCornerRadii.bottomTrailing,
                topTrailingRadius: layout.outerCornerRadii.topTrailing,
                style: .continuous)

            Image(nsImage: snapshot.image)
                .resizable()
                .interpolation(.high)
                .frame(width: layout.screenSize.width, height: layout.screenSize.height)
                .background(Color.black)
                .clipShape(screenShape)
                .padding(layout.bezel)
                .background(
                    LinearGradient(
                        colors: [Color(white: 0.115), Color(white: 0.075)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing),
                    in: outerShape)
                .overlay {
                    outerShape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing),
                            lineWidth: 1)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 6)
                .rotationEffect(.degrees(snapshot.rotationDegrees))
                .scaleEffect(scale)
                .blur(radius: blurRadius)
                .opacity(opacity)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .allowsHitTesting(false)
        .onAppear {
            let animation: Animation = direction == .outgoing
                ? .easeIn(duration: 0.18)
                : .easeOut(duration: 0.24)
            DispatchQueue.main.async {
                withAnimation(animation) {
                    animated = true
                }
            }
        }
    }
}

/// Unified simulator preview stage shared by iOS (including multi-display
/// foldables like iPhone Duo, iPhone Air, and iPad) and Android.
struct SimulatorDeviceStage: View {
    @Bindable var model: SimulatorSidebarModel
    let liveDisplayController: SimulatorLiveDisplayController
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let profile = model.chromeProfile
            let surfaceSize = activeSurfaceSize
            let display = profile.display(matching: surfaceSize)
            let isTurned = model.hasLiveStream && model.orientation.isLandscape
            let layout = SimulatorDeviceStageLayout(
                panelAspectSize: panelAspectSize(surfaceSize: surfaceSize, display: display),
                availableSize: proxy.size,
                isTurned: isTurned,
                isAndroid: model.isAndroid,
                isTablet: profile.isTablet,
                display: display,
                androidCornerRadiiPixels: profile.androidCornerRadiiPixels,
                androidPanelSize: profile.androidPanelSize)
            let rotationDegrees = model.hasLiveStream ? model.rotationDegrees : 0
            let androidPixels = CGSize(
                width: (layout.screenSize.width * displayScale).rounded(),
                height: (layout.screenSize.height * displayScale).rounded())

            deviceMockup(layout: layout, display: display)
                .animation(nil, value: layout)
                .animation(nil, value: rotationDegrees)
                .rotationEffect(.degrees(rotationDegrees))
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .onChange(of: androidPixels, initial: true) {
                    if model.isAndroid {
                        model.onAndroidDisplaySize?(androidPixels)
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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

    private func panelAspectSize(surfaceSize: CGSize, display: SimulatorDisplaySpec) -> CGSize {
        guard surfaceSize.width > 0, surfaceSize.height > 0 else {
            return display.logicalSize
        }
        if model.isAndroid {
            // Android stream frames stay in the panel's natural orientation
            // (landscape for tablets, portrait for phones).
            return surfaceSize
        }
        // iOS frames rotate in concert with the portrait-space chrome and buttons.
        return CGSize(
            width: min(surfaceSize.width, surfaceSize.height),
            height: max(surfaceSize.width, surfaceSize.height))
    }

    private func deviceMockup(
        layout: SimulatorDeviceStageLayout,
        display: SimulatorDisplaySpec
    ) -> some View {
        let screenShape = UnevenRoundedRectangle(
            topLeadingRadius: layout.screenCornerRadii.topLeading,
            bottomLeadingRadius: layout.screenCornerRadii.bottomLeading,
            bottomTrailingRadius: layout.screenCornerRadii.bottomTrailing,
            topTrailingRadius: layout.screenCornerRadii.topTrailing,
            style: .continuous)
        let outerShape = UnevenRoundedRectangle(
            topLeadingRadius: layout.outerCornerRadii.topLeading,
            bottomLeadingRadius: layout.outerCornerRadii.bottomLeading,
            bottomTrailingRadius: layout.outerCornerRadii.bottomTrailing,
            topTrailingRadius: layout.outerCornerRadii.topTrailing,
            style: .continuous)

        return ZStack {
            ZStack {
                if model.hasLiveStream {
                    SimulatorLiveDisplayView(controller: liveDisplayController)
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
            .padding(layout.bezel)
            .background(
                LinearGradient(
                    colors: [Color(white: 0.115), Color(white: 0.075)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                in: outerShape)
            .overlay {
                outerShape
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.28), Color.white.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing),
                        lineWidth: 1)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 6)

            // Sit above the thin bezel so bottom-edge Home swipes work even
            // when a drag starts on the bezel right below the screen.
            SimulatorTouchOverlayView(
                screenSize: layout.screenSize,
                bezelPadding: layout.bezel,
                onTouch: model.onTouch)

            if layout.hasHardwareButtons {
                hardwareBezelButtons(layout: layout, display: display)
            }
        }
        .frame(width: layout.outerSize.width, height: layout.outerSize.height)
    }

    private func hardwareBezelButtons(
        layout: SimulatorDeviceStageLayout,
        display: SimulatorDisplaySpec
    ) -> some View {
        let ptScale = min(layout.screenSize.width, layout.screenSize.height)
            / max(1, min(display.logicalSize.width, display.logicalSize.height))

        return ZStack {
            ForEach(display.buttons) { spec in
                let length = max(14, spec.lengthPoints * ptScale)
                let point = layout.buttonPosition(for: spec, length: length, ptScale: ptScale)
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
/// depresses while held down so long-presses work along any device edge.
private struct HardwareSideButton: View {
    let edge: SimulatorHardwareButtonSpec.Edge
    let length: CGFloat
    let help: String?
    let onPressChanged: (Bool) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        HardwareSideButtonBody(
            edge: edge,
            length: length,
            isHovered: isHovered,
            isPressed: isPressed)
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
            .accessibilityAddTraits(.isButton)
    }
}
