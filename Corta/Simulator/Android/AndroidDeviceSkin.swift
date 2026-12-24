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
import Foundation
import ImageIO
import Synchronization

/// A button drawn into a skin's artwork, in layout pixels.
nonisolated struct AndroidSkinButton: Sendable, Equatable {
    enum Edge: Sendable, Equatable {
        case left, right, top
    }

    let key: AndroidEmulatorManager.HardwareKey
    let edge: Edge
    var rect: CGRect
}

/// An official Android Studio / SDK device skin, read from the user's own
/// installation (Corta ships none of the artwork), in the panel's natural
/// orientation and in the skin's layout pixels.
nonisolated struct AndroidDeviceSkin: Sendable, Equatable {
    var name: String
    var backgroundImagePath: String
    var maskImagePath: String?
    var layoutSize: CGSize
    var backgroundRect: CGRect
    var screenRect: CGRect
    var screenCornerRadius: CGFloat
    var buttons: [AndroidSkinButton] = []

    /// Skins are stretched at most this far to match a panel they were not
    /// drawn for; past it the artwork would look wrong.
    static let aspectTolerance = 0.03

    // MARK: - Layout file

    /// Parses a skin directory's `layout` file (nested `name { key value }`
    /// blocks).
    static func parse(layout text: String, directory: URL) -> AndroidDeviceSkin? {
        let values = blocks(in: text)
        guard let display = values["parts.device.display"],
            let displayWidth = number(display["width"]), displayWidth > 0,
            let displayHeight = number(display["height"]), displayHeight > 0
        else { return nil }

        let preferred = displayWidth <= displayHeight ? "portrait" : "landscape"
        let other = preferred == "portrait" ? "landscape" : "portrait"
        guard let orientation = [preferred, other].first(where: { values["layouts.\($0)"] != nil }),
            let info = values["layouts.\(orientation)"],
            let width = number(info["width"]), width > 0,
            let height = number(info["height"]), height > 0
        else { return nil }

        var origin: CGPoint?
        var backgroundOrigin = CGPoint.zero
        var backgroundPart = "portrait"
        for (path, entry) in values where path.hasPrefix("layouts.\(orientation).part") {
            let position = CGPoint(x: number(entry["x"]) ?? 0, y: number(entry["y"]) ?? 0)
            if entry["name"] == "device" {
                // A rotated panel is not something the drawing code handles.
                guard (number(entry["rotation"]) ?? 0) == 0 else { return nil }
                origin = position
            } else if let name = entry["name"], values["parts.\(name).background"] != nil {
                backgroundPart = name
                backgroundOrigin = position
            }
        }
        let screenOrigin = origin
            ?? CGPoint(x: (width - displayWidth) / 2, y: (height - displayHeight) / 2)

        let imageName = values["parts.\(backgroundPart).background"]?["image"] ?? "back.webp"
        let background = directory.appendingPathComponent(imageName)
        guard isPlainFileName(imageName), let imageSize = pixelSize(of: background) else {
            return nil
        }
        let maskName = values["parts.\(backgroundPart).foreground"]?["mask"]
        let mask = maskName.flatMap { isPlainFileName($0) ? directory.appendingPathComponent($0) : nil }

        return AndroidDeviceSkin(
            name: directory.lastPathComponent,
            backgroundImagePath: background.path,
            maskImagePath: mask.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil },
            layoutSize: CGSize(width: width, height: height),
            backgroundRect: CGRect(origin: backgroundOrigin, size: imageSize),
            screenRect: CGRect(
                origin: screenOrigin, size: CGSize(width: displayWidth, height: displayHeight)),
            screenCornerRadius: max(0, number(display["corner_radius"]) ?? 0))
    }

    private static func blocks(in text: String) -> [String: [String: String]] {
        var stack: [String] = []
        var pending: String?
        var values: [String: [String: String]] = [:]
        let tokens = text.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .flatMap { line in
                line.replacingOccurrences(of: "{", with: " { ")
                    .replacingOccurrences(of: "}", with: " } ")
                    .split(whereSeparator: \.isWhitespace)
                    .map(String.init)
            }
        for token in tokens {
            switch token {
            case "{":
                stack.append(pending ?? "")
                pending = nil
            case "}":
                pending = nil
                if !stack.isEmpty { stack.removeLast() }
            default:
                if let key = pending {
                    values[stack.joined(separator: "."), default: [:]][key] = token
                    pending = nil
                } else {
                    pending = token
                }
            }
        }
        return values
    }

    private static func number(_ text: String?) -> CGFloat? {
        text.flatMap(Double.init).map { CGFloat($0) }
    }

    private static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != ".." && name != "."
    }

    private static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    // MARK: - Choosing a skin

    static func searchRoots(sdkRoot: URL?) -> [URL] {
        var roots = [
            "/Applications",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
        ].flatMap { applications in
            ["Android Studio.app", "Android Studio Preview.app"].map {
                URL(fileURLWithPath: applications, isDirectory: true)
                    .appendingPathComponent($0)
                    .appendingPathComponent("Contents/plugins/android/resources/device-art-resources")
            }
        }
        if let sdkRoot { roots.append(sdkRoot.appendingPathComponent("skins", isDirectory: true)) }
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// One installed skin the user can put around this panel.
    struct Choice: Sendable, Equatable, Identifiable {
        var id: String
        var title: String
    }

    /// Skins that can frame `panel` without stretching past the aspect limit,
    /// newest Pixel first. Folders are the official device-art names.
    static func choices(panel: CGSize, roots: [URL]) -> [Choice] {
        catalog(panel: panel, roots: roots).map {
            Choice(id: $0.name, title: displayName(for: $0.name))
        }
    }

    /// The skin for a panel of `panel` pixels.
    ///
    /// A name the user picked wins. Otherwise the AVD's own skin or device
    /// name is used when that artwork fits. Otherwise the newest installed
    /// Pixel that fits is used, so a generic 1080×2400 phone is not framed
    /// as a Pixel 6 just because that skin's pixels match exactly.
    /// The result's screen has exactly the panel's aspect ratio.
    static func resolve(
        panel: CGSize,
        skinPath: String?,
        names: [String],
        roots: [URL],
        preferredName: String? = nil
    ) -> AndroidDeviceSkin? {
        guard panel.width > 0, panel.height > 0 else { return nil }
        func load(_ directory: URL) -> AndroidDeviceSkin? {
            guard let text = try? String(
                contentsOf: directory.appendingPathComponent("layout"), encoding: .utf8),
                let skin = parse(layout: text, directory: directory),
                skin.aspectError(for: panel) <= aspectTolerance
            else { return nil }
            return skin
        }

        var chosen: AndroidDeviceSkin?
        if let preferredName, isPlainFileName(preferredName) {
            chosen = roots.lazy
                .map { $0.appendingPathComponent(preferredName, isDirectory: true) }
                .compactMap(load)
                .first
        }
        if chosen == nil, preferredName == nil, let skinPath, skinPath.hasPrefix("/") {
            chosen = load(URL(fileURLWithPath: skinPath, isDirectory: true))
        }
        if chosen == nil, preferredName == nil {
            let folders = names.map { $0.lowercased().replacingOccurrences(of: " ", with: "_") }
                .filter { !$0.isEmpty && isPlainFileName($0) }
            chosen = roots.lazy
                .flatMap { root in folders.map { root.appendingPathComponent($0, isDirectory: true) } }
                .compactMap(load)
                .first
        }
        if chosen == nil {
            chosen = catalog(panel: panel, roots: roots).first
        }
        guard var skin = chosen else { return nil }
        skin.buttons = buttons(for: skin)
        return skin.fitting(aspectOf: panel)
    }

    static func displayName(for folder: String) -> String {
        folder.split(separator: "_").map { part in
            let text = String(part)
            if text.allSatisfy(\.isNumber) { return text }
            if text == "xl" || text == "a" { return text.uppercased() }
            return text.prefix(1).uppercased() + text.dropFirst()
        }.joined(separator: " ")
    }

    private static func catalog(panel: CGSize, roots: [URL]) -> [AndroidDeviceSkin] {
        let excluded = ["wear", "tv_", "automotive", "watch", "ai_glasses", "desktop", "xr"]
        var seen = Set<String>()
        var skins: [AndroidDeviceSkin] = []
        for root in roots {
            let directories =
                (try? FileManager.default.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: nil)) ?? []
            for directory in directories {
                let name = directory.lastPathComponent
                guard seen.insert(name).inserted,
                    !excluded.contains(where: { name.hasPrefix($0) }),
                    let text = try? String(
                        contentsOf: directory.appendingPathComponent("layout"), encoding: .utf8),
                    let skin = parse(layout: text, directory: directory),
                    skin.aspectError(for: panel) <= aspectTolerance
                else { continue }
                skins.append(skin)
            }
        }
        return skins.sorted { $0.rank(for: panel) < $1.rank(for: panel) }
    }

    func aspectError(for panel: CGSize) -> Double {
        let mine = screenRect.width / max(1, screenRect.height)
        let wanted = panel.width / max(1, panel.height)
        return abs(Double(mine / wanted) - 1)
    }

    /// Lower is better: the newest Pixel, then the closest screen size, then
    /// aspect. Generation beats an exact older match so a modern shell wins,
    /// and a Pro skin does not replace the base model just because its aspect
    /// happens to be a little closer.
    private func rank(for panel: CGSize) -> (Int, Double, Double, String) {
        let generation = name.split(separator: "_")
            .dropFirst().first
            .flatMap { Int($0.prefix(while: \.isNumber)) } ?? 0
        let pixelRank = name.hasPrefix("pixel") ? generation + 1 : 0
        let sizeDelta =
            abs(Double(screenRect.width - panel.width))
            + abs(Double(screenRect.height - panel.height))
        return (
            -pixelRank,
            sizeDelta,
            (aspectError(for: panel) * 1_000).rounded(),
            name)
    }

    /// Stretches the artwork vertically until its screen has `panel`'s aspect
    /// ratio, so content fills the screen without bars or distortion.
    func fitting(aspectOf panel: CGSize) -> AndroidDeviceSkin {
        let wanted = screenRect.width * panel.height / panel.width
        let factor = wanted / screenRect.height
        func stretched(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: rect.minY * factor, width: rect.width, height: rect.height * factor)
        }
        var skin = self
        skin.layoutSize.height *= factor
        skin.backgroundRect = stretched(backgroundRect)
        skin.screenRect = stretched(screenRect)
        skin.buttons = buttons.map {
            var button = $0
            button.rect = stretched(button.rect)
            return button
        }
        return skin
    }

    // MARK: - Buttons in the artwork

    private static let buttonCache = Mutex<[String: [AndroidSkinButton]]>([:])

    /// A skin's layout file does not say where its buttons are, but the
    /// artwork draws them sticking out of the body's sides.
    static func buttons(for skin: AndroidDeviceSkin) -> [AndroidSkinButton] {
        guard skin.layoutSize.width <= skin.layoutSize.height else { return [] }
        if let cached = buttonCache.withLock({ $0[skin.backgroundImagePath] }) { return cached }
        let url = URL(fileURLWithPath: skin.backgroundImagePath)
        var found: [AndroidSkinButton] = []
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let alpha = alphaPlane(of: image)
        {
            let width = image.width
            let left = protrusions(alpha, width: width, height: image.height, fromRight: false)
            let right = protrusions(alpha, width: width, height: image.height, fromRight: true)
            let origin = skin.backgroundRect.origin
            found = classify(left: left, right: right).map { item in
                let run = item.run
                let x = item.edge == .left ? run.outerDepth : width - run.bodyDepth
                return AndroidSkinButton(
                    key: item.key, edge: item.edge,
                    rect: CGRect(
                        x: origin.x + CGFloat(x), y: origin.y + CGFloat(run.start),
                        width: CGFloat(run.bodyDepth - run.outerDepth),
                        height: CGFloat(run.end - run.start)))
            }
        }
        buttonCache.withLock { $0[skin.backgroundImagePath] = found }
        return found
    }

    struct Protrusion: Equatable {
        var start: Int
        var end: Int
        /// Distance from the image's edge to the button's face and to the body.
        var outerDepth: Int
        var bodyDepth: Int
    }

    private static func classify(
        left: [Protrusion], right: [Protrusion]
    ) -> [(key: AndroidEmulatorManager.HardwareKey, edge: AndroidSkinButton.Edge, run: Protrusion)] {
        func rocker(_ run: Protrusion, _ edge: AndroidSkinButton.Edge)
            -> [(AndroidEmulatorManager.HardwareKey, AndroidSkinButton.Edge, Protrusion)]
        {
            let middle = (run.start + run.end) / 2
            var up = run
            var down = run
            up.end = middle
            down.start = middle
            return [(.volumeUp, edge, up), (.volumeDown, edge, down)]
        }
        // Pixels: power above the volume rocker, both on the right.
        if right.count >= 2 {
            return [(.power, .right, right[0])] + rocker(right[1], .right)
        }
        // Older phones: one on each side, the rocker being the longer.
        if let one = left.first, let other = right.first {
            let leftIsRocker = one.end - one.start > other.end - other.start
            return leftIsRocker
                ? [(.power, .right, other)] + rocker(one, .left)
                : [(.power, .left, one)] + rocker(other, .right)
        }
        return []
    }

    private static func alphaPlane(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, width <= 8192, height <= 8192 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? alpha : nil
    }

    static func protrusions(_ alpha: [UInt8], width: Int, height: Int, fromRight: Bool) -> [Protrusion] {
        let depths: [Int?] = (0..<height).map { row in
            (0..<width / 2).first { column in
                alpha[row * width + (fromRight ? width - 1 - column : column)] > 128
            }
        }
        let middle = depths[(height / 4)..<(height * 3 / 4)].compactMap { $0 }.sorted()
        guard !middle.isEmpty else { return [] }
        let body = middle[middle.count * 3 / 4]

        var runs: [Protrusion] = []
        var start: Int?
        var outer = body
        for row in 0...height {
            if row < height, let depth = depths[row], depth <= body - 4 {
                if start == nil {
                    start = row
                    outer = depth
                }
                outer = min(outer, depth)
            } else if let from = start {
                let length = row - from
                if length > height / 40, length < height / 4 {
                    runs.append(Protrusion(start: from, end: row, outerDepth: outer, bodyDepth: body))
                }
                start = nil
            }
        }
        return runs
    }
}

/// Where a skin's layers go for a given amount of room, in points.
nonisolated struct AndroidSkinGeometry: Equatable {
    let size: CGSize
    let background: CGRect
    let screen: CGRect
    let cornerRadius: CGFloat
    /// Points per layout pixel.
    let scale: CGFloat

    /// Fits the whole skin into `available` with the screen on whole device
    /// pixels, so no seam shows between it and the bezel at any size.
    init(skin: AndroidDeviceSkin, available: CGSize, backingScale: CGFloat) {
        let backing = max(1, backingScale)
        let fit = max(0, min(
            available.width / max(1, skin.layoutSize.width),
            available.height / max(1, skin.layoutSize.height)))
        let screenPixels = max(1, (skin.screenRect.width * fit * backing).rounded(.down))
        let scale = screenPixels / (skin.screenRect.width * backing)
        func snapped(_ value: CGFloat) -> CGFloat { (value * scale * backing).rounded() / backing }

        self.scale = scale
        self.size = CGSize(
            width: skin.layoutSize.width * scale, height: skin.layoutSize.height * scale)
        self.screen = CGRect(
            x: snapped(skin.screenRect.minX), y: snapped(skin.screenRect.minY),
            width: screenPixels / backing, height: snapped(skin.screenRect.height))
        self.background = CGRect(
            x: skin.backgroundRect.minX * scale, y: skin.backgroundRect.minY * scale,
            width: skin.backgroundRect.width * scale, height: skin.backgroundRect.height * scale)
        self.cornerRadius = skin.screenCornerRadius * scale
    }

    func rect(for button: AndroidSkinButton) -> CGRect {
        CGRect(
            x: button.rect.minX * scale, y: button.rect.minY * scale,
            width: button.rect.width * scale, height: button.rect.height * scale)
    }
}
