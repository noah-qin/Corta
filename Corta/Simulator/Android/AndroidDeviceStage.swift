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

extension AndroidDeviceSkin {
    /// The shell drawn when no Android Studio or SDK skin fits the panel.
    static func plain(panel: CGSize) -> AndroidDeviceSkin {
        let short = min(panel.width, panel.height)
        let bezel = (short * 0.035).rounded()
        let proud = (bezel * 0.4).rounded()
        let landscape = panel.width > panel.height
        let body = CGRect(
            x: 0, y: landscape ? proud : 0,
            width: panel.width + bezel * 2, height: panel.height + bezel * 2)
        var skin = AndroidDeviceSkin(
            name: "plain",
            backgroundImagePath: "",
            maskImagePath: nil,
            layoutSize: CGSize(width: body.maxX + (landscape ? 0 : proud), height: body.maxY),
            backgroundRect: body,
            screenRect: CGRect(x: bezel, y: body.minY + bezel, width: panel.width, height: panel.height),
            screenCornerRadius: (short * 0.08).rounded())
        skin.buttons = skin.drawnButtons()
        return skin
    }

    /// Stand-ins for a shell whose artwork shows no buttons.
    func drawnButtons() -> [AndroidSkinButton] {
        let body = backgroundRect
        let landscape = body.width > body.height
        let span = landscape ? body.width : body.height
        let thickness = (min(body.width, body.height) * 0.014).rounded()
        let entries: [(AndroidEmulatorManager.HardwareKey, CGFloat, CGFloat)] = [
            (.power, 0.14, 0.07), (.volumeUp, 0.25, 0.07), (.volumeDown, 0.325, 0.07),
        ]
        return entries.map { key, start, length in
            let rect = landscape
                ? CGRect(
                    x: body.minX + span * start, y: body.minY - thickness,
                    width: span * length, height: thickness)
                : CGRect(
                    x: body.maxX, y: body.minY + span * start,
                    width: thickness, height: span * length)
            return AndroidSkinButton(key: key, edge: landscape ? .top : .right, rect: rect)
        }
    }
}

/// The Android device in the sidebar: the skin's artwork, the live screen
/// exactly on its screen area, and its buttons.
struct AndroidDeviceStage: View {
    @Bindable var model: SimulatorSidebarModel
    let liveDisplayController: SimulatorLiveDisplayController
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let margins = max(0, PaneSurfaceView.gap - PaneSurfaceView.margin) + PaneSurfaceView.margin
            let overhead = margins + 24 + 16
            let height = max(80, proxy.size.height - 16)
            let portraitWidth = max(80, min(proxy.size.width, model.portraitTargetWidth - overhead))
            let landscapeWidth = max(80, min(proxy.size.width, model.landscapeTargetWidth - overhead))

            let skin = shell
            let naturalLandscape = skin.layoutSize.width > skin.layoutSize.height
            let geometry = AndroidSkinGeometry(
                skin: skin,
                available: CGSize(
                    width: naturalLandscape ? landscapeWidth : portraitWidth, height: height),
                backingScale: displayScale)
            let turned = model.hasLiveStream && model.orientation.isLandscape
            let turnedScale = min(
                (naturalLandscape ? portraitWidth : landscapeWidth) / max(1, geometry.size.height),
                height / max(1, geometry.size.width))
            let fit = turned ? turnedScale : 1
            let pixels = CGSize(
                width: (geometry.screen.width * fit * displayScale).rounded(),
                height: (geometry.screen.height * fit * displayScale).rounded())

            mockup(skin: skin, geometry: geometry)
                .rotationEffect(.degrees(model.hasLiveStream ? model.rotationDegrees : 0))
                .scaleEffect(fit)
                .animation(.spring(response: 0.42, dampingFraction: 0.84), value: model.rotationDegrees)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .onChange(of: pixels, initial: true) {
                    model.onAndroidDisplaySize?(pixels)
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var shell: AndroidDeviceSkin {
        guard var skin = model.chromeProfile.androidSkin else {
            let size = model.chromeProfile.androidPanelSize
            return .plain(panel: size.width > 0 ? size : CGSize(width: 1080, height: 2400))
        }
        if skin.buttons.isEmpty { skin.buttons = skin.drawnButtons() }
        return skin
    }

    private func mockup(skin: AndroidDeviceSkin, geometry: AndroidSkinGeometry) -> some View {
        let screen = geometry.screen
        let artwork = AndroidSkinImages.image(at: skin.backgroundImagePath)
        return ZStack {
            Group {
                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .interpolation(.high)
                } else {
                    RoundedRectangle(cornerRadius: geometry.cornerRadius + screen.minX - geometry.background.minX)
                        .fill(Color(white: 0.09))
                        .overlay {
                            RoundedRectangle(cornerRadius: geometry.cornerRadius + screen.minX - geometry.background.minX)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        }
                }
            }
            .frame(width: geometry.background.width, height: geometry.background.height)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 6)
            .position(x: geometry.background.midX, y: geometry.background.midY)
            .allowsHitTesting(false)

            ZStack {
                if model.hasLiveStream {
                    SimulatorLiveDisplayView(controller: liveDisplayController)
                        .frame(width: screen.width, height: screen.height)
                } else if let image = model.previewImage {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: screen.width, height: screen.height)
                }
                SimulatorTouchOverlayView(screenSize: screen.size, onTouch: model.onTouch)
            }
            .frame(width: screen.width, height: screen.height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: geometry.cornerRadius, style: .circular))
            .position(x: screen.midX, y: screen.midY)

            if let path = skin.maskImagePath, let mask = AndroidSkinImages.image(at: path) {
                Image(nsImage: mask)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: screen.width, height: screen.height)
                    .position(x: screen.midX, y: screen.midY)
                    .allowsHitTesting(false)
            }

            ForEach(skin.buttons, id: \.key) { button in
                AndroidShellButton(
                    button: button,
                    rect: geometry.rect(for: button),
                    isDrawn: artwork == nil || skin.isDrawn(button)
                ) { action in
                    model.onAndroidKey?(button.key, action)
                }
            }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
    }
}

extension AndroidDeviceSkin {
    /// Whether a button lies outside the artwork and so has to be painted.
    func isDrawn(_ button: AndroidSkinButton) -> Bool {
        !backgroundRect.insetBy(dx: -0.5, dy: -0.5).contains(button.rect)
    }
}

/// One hardware button: held down for as long as the pointer is, so Android
/// sees a long press where the user makes one.
private struct AndroidShellButton: View {
    let button: AndroidSkinButton
    let rect: CGRect
    let isDrawn: Bool
    let send: (AndroidEmulatorMessages.KeyAction) -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        // The artwork's buttons are a few points wide; the target is wider.
        let outset: CGFloat = 5
        let vertical = button.edge != .top
        ZStack {
            Color.clear
            Capsule(style: .continuous)
                .fill(fill)
                .frame(
                    width: max(isDrawn ? 3 : 2, rect.width),
                    height: max(isDrawn ? 3 : 2, rect.height))
        }
        .frame(
            width: rect.width + (vertical ? outset * 2 : 0),
            height: rect.height + (vertical ? 0 : outset * 2))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in setPressed(true) }
                .onEnded { _ in setPressed(false) })
        .onDisappear { setPressed(false) }
        .position(x: rect.midX, y: rect.midY)
        .help(title)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { send(.press) }
    }

    private var fill: Color {
        if isPressed { return Color.accentColor.opacity(0.9) }
        if isHovered { return Color.accentColor.opacity(0.55) }
        return isDrawn ? Color(white: 0.34) : .clear
    }

    private var title: String {
        switch button.key {
        case .power: L10n.text("simulator.sidebar.lock")
        case .volumeUp: L10n.text("simulator.sidebar.volumeUp")
        case .volumeDown: L10n.text("simulator.sidebar.volumeDown")
        case .back: L10n.text("simulator.sidebar.back")
        case .home: L10n.text("simulator.sidebar.home")
        case .overview: L10n.text("simulator.sidebar.recents")
        }
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        send(pressed ? .down : .up)
    }
}

/// Picks which official shell frames the running Android device.
struct AndroidSkinPickerPopover: View {
    let choices: [AndroidDeviceSkin.Choice]
    let selected: String?
    let automaticTitle: String?
    let onSelect: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.text("simulator.sidebar.shell"))
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)
            row(
                title: automaticLabel,
                selected: selected == nil
            ) { onSelect(nil) }
            Divider().padding(.vertical, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(choices) { choice in
                        row(title: choice.title, selected: selected == choice.id) {
                            onSelect(choice.id)
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(.bottom, 8)
        .frame(width: 220)
    }

    private var automaticLabel: String {
        let base = L10n.text("simulator.sidebar.shellAutomatic")
        guard let automaticTitle, !automaticTitle.isEmpty else { return base }
        return "\(base) · \(automaticTitle)"
    }

    private func row(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private enum AndroidSkinImages {
    private static var cache: [String: NSImage] = [:]

    static func image(at path: String) -> NSImage? {
        if let cached = cache[path] { return cached }
        guard !path.isEmpty, let image = NSImage(contentsOfFile: path) else { return nil }
        cache[path] = image
        return image
    }
}
