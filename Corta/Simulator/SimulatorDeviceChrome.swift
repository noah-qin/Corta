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

import CoreGraphics
import ImageIO
import Foundation
import Synchronization

/// Per-corner radii supporting both symmetric screens and asymmetric
/// foldables (such as iPhone Duo's outer hinge edge).
nonisolated struct SimulatorCornerRadii: Sendable, Equatable {
    let topLeading: CGFloat
    let topTrailing: CGFloat
    let bottomLeading: CGFloat
    let bottomTrailing: CGFloat

    static let zero = SimulatorCornerRadii(
        topLeading: 0,
        topTrailing: 0,
        bottomLeading: 0,
        bottomTrailing: 0)

    static func uniform(_ radius: CGFloat) -> SimulatorCornerRadii {
        let clamped = max(0, radius)
        return SimulatorCornerRadii(
            topLeading: clamped,
            topTrailing: clamped,
            bottomLeading: clamped,
            bottomTrailing: clamped)
    }

    var isZero: Bool {
        topLeading <= 0 && topTrailing <= 0 && bottomLeading <= 0 && bottomTrailing <= 0
    }

    func inset(by delta: CGFloat) -> SimulatorCornerRadii {
        SimulatorCornerRadii(
            topLeading: max(0, topLeading + delta),
            topTrailing: max(0, topTrailing + delta),
            bottomLeading: max(0, bottomLeading + delta),
            bottomTrailing: max(0, bottomTrailing + delta))
    }

    func scaled(by factor: CGFloat, maxRadius: CGFloat) -> SimulatorCornerRadii {
        SimulatorCornerRadii(
            topLeading: min(maxRadius, max(0, topLeading * factor)),
            topTrailing: min(maxRadius, max(0, topTrailing * factor)),
            bottomLeading: min(maxRadius, max(0, bottomLeading * factor)),
            bottomTrailing: min(maxRadius, max(0, bottomTrailing * factor)))
    }
}

/// Describes a physical hardware button on an iOS or iPadOS simulator bezel,
/// derived generically from Apple's `DeviceKit` `chrome.json` metadata.
nonisolated struct SimulatorHardwareButtonSpec: Sendable, Hashable, Identifiable {
    enum Edge: String, Sendable, Hashable {
        case left
        case right
        case top
        case bottom
    }

    enum Alignment: String, Sendable, Hashable {
        case leading
        case trailing
        case center
    }

    let id: String
    let accessibilityTitle: String
    let edge: Edge
    let alignment: Alignment
    let offsetPoints: CGFloat
    let lengthPoints: CGFloat
    let usagePage: UInt32
    let usage: UInt32
}

/// Geometry is measured in the asset's native coordinate space. Use only
/// a local background whose display rectangle agrees with this device.
nonisolated struct SimulatorShellAsset: Sendable, Equatable {
    let url: URL
    let size: CGSize
    let screen: CGRect
    var segments: [URL] = []
    var bodyBounds: CGRect?

    static func apple(bundle: URL?, logicalSize: CGSize) -> Self? {
        guard let bundle else { return nil }
        let root = bundle.appendingPathComponent("Contents/Resources")
        guard let data = try? Data(contentsOf: root.appendingPathComponent("chrome.json")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let images = json["images"] as? [String: Any],
            let sizing = images["sizing"] as? [String: NSNumber],
            let left = sizing["leftWidth"], let top = sizing["topHeight"],
            let right = sizing["rightWidth"], let bottom = sizing["bottomHeight"] else { return nil }
        // Some device types share a composite whose opening is sized for a
        // different display. Prefer the matching PDF, then use its eight
        // original corners and edges without stretching the entire shell.
        if let name = images["composite"] as? String, !name.contains("/"),
           let asset = composite(url: root.appendingPathComponent(name + ".pdf"),
                                 logicalSize: logicalSize, sizing: sizing) { return asset }
        let order = ["bottomLeft", "bottom", "bottomRight", "left", "right", "topLeft", "top", "topRight"]
        let pieces = order.compactMap { key -> URL? in
            guard let file = images[key] as? String, !file.contains("/") else { return nil }
            return root.appendingPathComponent(file + ".pdf")
        }
        let size = CGSize(width: logicalSize.width + left.doubleValue + right.doubleValue,
                          height: logicalSize.height + top.doubleValue + bottom.doubleValue)
        guard pieces.count == order.count, (1...4096).contains(size.width), (1...4096).contains(size.height),
            size.width * size.height <= 4_194_304, logicalSize.width > 0, logicalSize.height > 0,
            [left, right, top, bottom].allSatisfy({ (0...256).contains($0.doubleValue) }) else { return nil }
        let screen = CGRect(origin: CGPoint(x: left.doubleValue, y: top.doubleValue), size: logicalSize)
        return Self(url: root, size: size, screen: screen, segments: pieces)
    }

    private static func composite(url: URL, logicalSize: CGSize, sizing: [String: NSNumber]) -> Self? {
        guard let left = sizing["leftWidth"], let top = sizing["topHeight"],
            let right = sizing["rightWidth"], let bottom = sizing["bottomHeight"],
            [left, top, right, bottom].allSatisfy({ (0...256).contains($0.doubleValue) }),
            let page = CGPDFDocument(url as CFURL)?.page(at: 1) else { return nil }
        let size = page.getBoxRect(.mediaBox).size
        let rect = CGRect(x: left.doubleValue, y: top.doubleValue,
                          width: size.width - left.doubleValue - right.doubleValue,
                          height: size.height - top.doubleValue - bottom.doubleValue)
        guard rect.width > 0, rect.height > 0, abs(rect.width - logicalSize.width) < 3,
            abs(rect.height - logicalSize.height) < 3 else { return nil }
        return Self(url: url, size: size, screen: rect, bodyBounds: opaqueBounds(page, size: size, screen: rect))
    }

    /// DeviceKit includes transparent margins in composite PDFs. Sample
    /// their straight edges once when resolving the cached profile.
    private static func opaqueBounds(_ page: CGPDFPage, size: CGSize, screen: CGRect) -> CGRect? {
        guard (1...2048).contains(size.width), (1...2048).contains(size.height) else { return nil }
        let width = Int(size.width), height = Int(size.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.clear(CGRect(origin: .zero, size: size))
        context.drawPDFPage(page)
        return withExtendedLifetime(context) {
            func opaque(_ pixel: Int) -> Bool { data[4 * pixel + 3] >= 128 }
            let row = width * (height / 2)
            let column = width / 2
            guard let left = (0..<width).first(where: { opaque(row + $0) }),
                let right = (0..<width).last(where: { opaque(row + $0) }),
                let top = (0..<height).first(where: { opaque(column + $0 * width) }),
                let bottom = (0..<height).last(where: { opaque(column + $0 * width) }) else { return nil }
            let body = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            return body.contains(screen) ? body : nil
        }
    }

    var marginRatio: CGFloat {
        max(screen.minX, screen.minY, size.width - screen.maxX, size.height - screen.maxY)
            / max(1, min(screen.width, screen.height))
    }
}

/// Display geometry and bezel button layout for one integrated screen on a
/// simulator (a foldable like iPhone Duo exposes two separate displays).
nonisolated struct SimulatorDisplaySpec: Sendable, Equatable {
    let screenID: Int
    let pixelSize: CGSize
    let logicalSize: CGSize
    let cornerRadii: SimulatorCornerRadii
    let bezelRatio: CGFloat
    let buttons: [SimulatorHardwareButtonSpec]
    var shell: SimulatorShellAsset?
}

/// Universal hardware geometry and bezel button layout for any iPhone, iPad,
/// or Android emulator, parsed directly from Apple's `.simdevicetype` plists /
/// `.devicechrome` JSON and Android AVD metadata — zero hardcoded model names.
nonisolated struct SimulatorDeviceChromeProfile: Sendable, Equatable {
    let logicalScreenSize: CGSize
    let screenCornerRadiusPoints: CGFloat
    let bezelRatio: CGFloat
    let isTablet: Bool
    let buttons: [SimulatorHardwareButtonSpec]
    /// The Android panel in its natural orientation, in pixels.
    var androidPanelSize: CGSize = .zero
    var androidSkin: AndroidDeviceSkin?
    var androidCamera: CGRect?
    /// Baked-in rounded corner radii reported by the Android display (or skin
    /// layout hint prior to live `dumpsys display`), in natural panel pixels.
    var androidCornerRadiiPixels: SimulatorCornerRadii?
    /// All integrated displays reported by the device profile (1 for standard
    /// devices, 2+ for foldables like iPhone Duo).
    var displays: [SimulatorDisplaySpec] = []

    var screenRadiusRatio: CGFloat {
        let shortEdge = max(1, min(logicalScreenSize.width, logicalScreenSize.height))
        return max(0, min(screenCornerRadiusPoints / shortEdge, 0.22))
    }

    /// Selects the display matching a live framebuffer or preview size.
    func display(matching surfaceSize: CGSize) -> SimulatorDisplaySpec {
        guard !displays.isEmpty else {
            return SimulatorDisplaySpec(
                screenID: 1,
                pixelSize: logicalScreenSize,
                logicalSize: logicalScreenSize,
                cornerRadii: .uniform(screenCornerRadiusPoints),
                bezelRatio: bezelRatio,
                buttons: buttons, shell: androidSkin?.asset)
        }
        guard displays.count > 1, surfaceSize.width > 0, surfaceSize.height > 0 else {
            return displays[0]
        }

        let normW = min(surfaceSize.width, surfaceSize.height)
        let normH = max(surfaceSize.width, surfaceSize.height)
        let targetAspect = normW / max(1, normH)

        // Prefer an exact pixel match (handles live IOSurface updates cleanly).
        if let exact = displays.min(by: { lhs, rhs in
            pixelDistance(lhs.pixelSize, to: (normW, normH)) < pixelDistance(rhs.pixelSize, to: (normW, normH))
        }), pixelDistance(exact.pixelSize, to: (normW, normH)) <= 4 {
            return exact
        }

        // Fall back to aspect-ratio similarity (handles scaled preview images).
        return displays.min(by: { lhs, rhs in
            aspectDistance(lhs.logicalSize, to: targetAspect) < aspectDistance(rhs.logicalSize, to: targetAspect)
        }) ?? displays[0]
    }

    private func pixelDistance(_ size: CGSize, to target: (CGFloat, CGFloat)) -> CGFloat {
        let w = min(size.width, size.height)
        let h = max(size.width, size.height)
        return abs(w - target.0) + abs(h - target.1)
    }

    private func aspectDistance(_ size: CGSize, to targetAspect: CGFloat) -> CGFloat {
        let w = min(size.width, size.height)
        let h = max(size.width, size.height)
        guard w > 0, h > 0 else { return .greatestFiniteMagnitude }
        return abs((w / h) - targetAspect)
    }

    static let defaultPhone = SimulatorDeviceChromeProfile(
        logicalScreenSize: CGSize(width: 402, height: 874),
        screenCornerRadiusPoints: 55,
        bezelRatio: 0.030,
        isTablet: false,
        buttons: fallbackButtons(isTablet: false))

    static let defaultTablet = SimulatorDeviceChromeProfile(
        logicalScreenSize: CGSize(width: 820, height: 1180),
        screenCornerRadiusPoints: 18,
        bezelRatio: 0.026,
        isTablet: true,
        buttons: fallbackButtons(isTablet: true))

    static func fallbackButtons(isTablet: Bool) -> [SimulatorHardwareButtonSpec] {
        if isTablet {
            return tabletButtons()
        }
        return [
            SimulatorHardwareButtonSpec(
                id: "volume-up",
                accessibilityTitle: "Volume Up",
                edge: .left,
                alignment: .leading,
                offsetPoints: 221,
                lengthPoints: 64,
                usagePage: 12,
                usage: 233),
            SimulatorHardwareButtonSpec(
                id: "volume-down",
                accessibilityTitle: "Volume Down",
                edge: .left,
                alignment: .leading,
                offsetPoints: 300,
                lengthPoints: 64,
                usagePage: 12,
                usage: 234),
            SimulatorHardwareButtonSpec(
                id: "power",
                accessibilityTitle: "Sleep/Wake",
                edge: .right,
                alignment: .leading,
                offsetPoints: 262,
                lengthPoints: 101,
                usagePage: 12,
                usage: 48),
        ]
    }

    private static func tabletButtons() -> [SimulatorHardwareButtonSpec] {
        return [
            SimulatorHardwareButtonSpec(
                id: "volume-up",
                accessibilityTitle: "Volume Up",
                edge: .right,
                alignment: .leading,
                offsetPoints: 120,
                lengthPoints: 52,
                usagePage: 12,
                usage: 233),
            SimulatorHardwareButtonSpec(
                id: "volume-down",
                accessibilityTitle: "Volume Down",
                edge: .right,
                alignment: .leading,
                offsetPoints: 182,
                lengthPoints: 52,
                usagePage: 12,
                usage: 234),
            SimulatorHardwareButtonSpec(
                id: "power",
                accessibilityTitle: "Sleep/Wake",
                edge: .top,
                alignment: .trailing,
                offsetPoints: -84,
                lengthPoints: 63,
                usagePage: 12,
                usage: 48),
        ]
    }
}
