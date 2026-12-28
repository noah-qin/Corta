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

/// All decoration lives outside the live surface. Snapshots already have
/// Android's rotation applied, as do the emulator's live Image messages.
struct AndroidStageFrame {
    let layout: SimulatorDeviceStageLayout
    let skin: AndroidDeviceSkin?
    let camera: CGRect?
    let degrees: Double
    let screen: CGSize
    let tablet: Bool

    init?(model: SimulatorSidebarModel, layout: SimulatorDeviceStageLayout) {
        guard model.isAndroid, model.frameStyle == .device else { return nil }
        let profile = model.chromeProfile
        let panel = profile.androidPanelSize
        let orientation = model.hasLiveStream
            ? model.androidDisplay.orientation ?? model.orientation : model.orientation
        let rotated = orientation.isLandscape
        let size = layout.screenSize
        let natural = rotated ? CGSize(width: size.height, height: size.width) : size
        self.layout = layout
        screen = natural
        tablet = model.androidDisplay.mode.map { $0 == .tablet || $0 == .desktop } ?? profile.isTablet
        degrees = SimulatorSidebarViewController.canonicalDegrees(for: orientation)
        // A resized or folding panel may no longer match the AVD's original
        // shape. Never stretch a different screen's mask over the new one.
        let matches = panel.width > 0 && panel.height > 0 &&
            abs(natural.width - natural.height * panel.width / panel.height) < max(2, natural.width * 0.01)
        skin = matches ? profile.androidSkin : nil
        if matches, skin?.mask == nil, let hole = profile.androidCamera {
            camera = hole.applying(CGAffineTransform(scaleX: natural.width / panel.width,
                                                     y: natural.height / panel.height))
        } else {
            camera = nil
        }
    }

    // The SDK mask contains the finished glass edge. The live surface
    // must extend *under* that edge. Applying the larger OS squircle here
    // too leaves a crescent of the window visible on the Pixel 10 Pro XL.
    var screenClipRadii: SimulatorCornerRadii {
        guard let skin, skin.mask != nil, let corners = skin.corners else { return layout.screenCornerRadii }
        return corners.scaled(by: screen.width / skin.asset.screen.width,
                              maxRadius: min(screen.width, screen.height) / 2)
    }

    var outer: CGSize {
        CGSize(width: screen.width + 2 * layout.bezel, height: screen.height + 2 * layout.bezel)
    }

    @ViewBuilder
    var background: some View {
        if let skin {
            let asset = skin.asset
            let scaleX = screen.width / asset.screen.width
            let scaleY = screen.height / asset.screen.height
            Image(decorative: skin.back, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: asset.size.width * scaleX, height: asset.size.height * scaleY)
                .offset(x: (asset.size.width / 2 - asset.screen.midX) * scaleX,
                        y: (asset.size.height / 2 - asset.screen.midY) * scaleY)
                .rotationEffect(.degrees(degrees))
        } else {
            AndroidVectorBezel(size: outer, radii: layout.outerCornerRadii, bezel: layout.bezel, tablet: tablet)
                .rotationEffect(.degrees(degrees))
        }
    }

    @ViewBuilder
    var foreground: some View {
        if let mask = skin?.mask {
            Image(decorative: mask, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: screen.width, height: screen.height)
                .rotationEffect(.degrees(degrees))
        } else if let camera {
            Circle()
                .fill(.black)
                .overlay {
                    Circle()
                        .fill(RadialGradient(
                            colors: [Color(red: 0.24, green: 0.29, blue: 0.38), Color(white: 0.06), .black],
                            center: UnitPoint(x: 0.36, y: 0.36), startRadius: 0, endRadius: camera.width * 0.35))
                        .frame(width: camera.width * 0.65, height: camera.height * 0.65)
                }
                .frame(width: camera.width, height: camera.height)
                .position(x: camera.midX, y: camera.midY)
                .frame(width: screen.width, height: screen.height)
                .rotationEffect(.degrees(degrees))
        }
    }
}

/// Rasterize only the static rim at the window scale. Never flatten the
/// CAMetalLayer into a SwiftUI compositing group or a bitmap mask.
private struct AndroidVectorBezel: View {
    let size: CGSize
    let radii: SimulatorCornerRadii
    let bezel: CGFloat
    let tablet: Bool
    @Environment(\.displayScale) private var scale

    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 4
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    var body: some View {
        if let image = cachedImage {
            Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
        } else {
            rim
        }
    }

    private var cachedImage: NSImage? {
        let cost = size.width * size.height * scale * scale * 4
        guard cost > 0, cost <= 16 * 1024 * 1024 else { return nil }
        let key = "\(size)-\(radii)-\(bezel)-\(tablet)-\(scale)" as NSString
        if let hit = Self.images.object(forKey: key) { return hit }
        let renderer = ImageRenderer(content: rim)
        renderer.scale = scale
        guard let image = renderer.nsImage else { return nil }
        Self.images.setObject(image, forKey: key, cost: Int(cost))
        return image
    }

    private var rim: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radii.topLeading, bottomLeadingRadius: radii.bottomLeading,
            bottomTrailingRadius: radii.bottomTrailing, topTrailingRadius: radii.topTrailing, style: .continuous)
        let rail = max(1.3, min(bezel * 0.30, 4))
        let alloy = LinearGradient(
            colors: [0.26, 0.70, 0.30, 0.16, 0.28, 0.18, 0.42, 0.20].map { Color(white: $0) },
            startPoint: .topLeading, endPoint: .bottomTrailing)
        return ZStack(alignment: .top) {
            shape.fill(Color(white: 0.035))
            shape.strokeBorder(alloy, lineWidth: rail)
            shape.strokeBorder(.black.opacity(0.60), lineWidth: 0.5)
            shape.inset(by: rail).strokeBorder(.black, lineWidth: 0.8)
            shape.inset(by: rail + 0.8).strokeBorder(.white.opacity(0.12), lineWidth: 0.55)
            if !tablet && size.height > size.width {
                Capsule().fill(Color(white: 0.005))
                    .frame(width: size.width * 0.135, height: max(1, bezel * 0.12))
                    .offset(y: rail + 0.5)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
