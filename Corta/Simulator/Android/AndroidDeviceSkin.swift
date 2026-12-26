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
import UniformTypeIdentifiers

/// One SDK layout, decoded on the profile resolver queue. Keep the two
/// bitmaps together so a partial installation cannot cover a live panel.
nonisolated final class AndroidDeviceSkin: Sendable, Equatable {
    let asset: SimulatorShellAsset
    let back: CGImage
    let mask: CGImage?
    let corners: SimulatorCornerRadii?

    static func == (lhs: AndroidDeviceSkin, rhs: AndroidDeviceSkin) -> Bool { lhs === rhs }

    // Reuse bitmaps across discovery refreshes without keeping a closed
    // sidebar's full-resolution artwork resident.
    private struct Cache {
        weak var last: AndroidDeviceSkin?
    }

    private static let cache = Mutex(Cache())
    private let files: [File]

    static func resolve(metadata: AndroidAVDMetadata, panel: CGSize, sdk: URL?) -> AndroidDeviceSkin? {
        guard let sdk else { return nil }
        let root = sdk.appendingPathComponent("skins", isDirectory: true).resolvingSymlinksInPath()
        var directories: [URL] = []
        if let path = metadata.skinPath, path.hasPrefix("/") {
            let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            if directory.path.hasPrefix(root.path + "/") { directories.append(directory) }
        }
        for name in [metadata.skinName, metadata.deviceName].compactMap({ $0 }) {
            guard name.range(of: #"^[a-zA-Z0-9_-]{1,100}$"#, options: .regularExpression) != nil else { continue }
            let directory = root.appendingPathComponent(name, isDirectory: true)
            if !directories.contains(directory) { directories.append(directory) }
        }
        // Some foldables store separate layouts for the open and closed panels.
        for base in directories {
            for path in [base, base.appendingPathComponent("default"), base.appendingPathComponent("closed")] {
                guard path.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { continue }
                if let skin = load(directory: path, panel: panel) { return skin }
            }
        }
        return nil
    }

    private static func load(directory: URL, panel: CGSize) -> AndroidDeviceSkin? {
        guard let layout = File(directory, "layout", limit: 262_144),
            let back = File(directory, "back.webp"),
            let text = try? String(contentsOf: layout.url, encoding: .utf8),
            let parsed = Layout(text: text, panel: panel) else { return nil }
        var files = [layout, back]
        if parsed.hasMask {
            guard let mask = File(directory, "mask.webp") else { return nil }
            files.append(mask)
        }
        if let cached = cache.withLock({ $0.last }), cached.files == files, cached.asset.screen.size == panel {
            return cached
        }
        guard let skin = AndroidDeviceSkin(files: files, layout: parsed) else { return nil }
        cache.withLock { $0.last = skin }
        return skin
    }

    private init?(files: [File], layout: Layout) {
        guard let back = files[1].image() else { return nil }
        let size = CGSize(width: back.width, height: back.height)
        let screen = layout.screen
        guard CGRect(origin: .zero, size: size).contains(screen),
            screen.width >= size.width * 0.75, screen.height >= size.height * 0.75 else { return nil }
        if layout.hasMask {
            guard let mask = files[2].image(), CGSize(width: mask.width, height: mask.height) == screen.size,
                mask.alphaInfo != .none, mask.alphaInfo != .noneSkipFirst, mask.alphaInfo != .noneSkipLast
            else { return nil }
            self.mask = mask
        } else {
            mask = nil
        }
        self.files = files
        self.back = back
        asset = SimulatorShellAsset(url: files[1].url, size: size, screen: screen)
        corners = layout.radius.map(SimulatorCornerRadii.uniform)
    }
}

nonisolated private extension AndroidDeviceSkin {
    struct File: Equatable {
        let url: URL
        let size: Int
        let modified: Date

        init?(_ root: URL, _ name: String, limit: Int = 8_388_608) {
            let file = root.appendingPathComponent(name)
            guard file.resolvingSymlinksInPath().path == file.path,
                let values = try? file.resourceValues(forKeys: [
                    .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                ]),
                values.isRegularFile == true, let size = values.fileSize, (1...limit).contains(size),
                let modified = values.contentModificationDate else { return nil }
            url = file
            self.size = size
            self.modified = modified
        }

        func image() -> CGImage? {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                CGImageSourceGetType(source) as String? == UTType.webP.identifier,
                CGImageSourceGetCount(source) == 1,
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = props[kCGImagePropertyPixelWidth] as? Int,
                let height = props[kCGImagePropertyPixelHeight] as? Int,
                (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216
            else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }

    struct Layout {
        let screen: CGRect
        let radius: CGFloat?
        let hasMask: Bool

        init?(text: String, panel: CGSize) {
            guard text.range(of: #"image\s+back\.webp\b"#, options: .regularExpression) != nil,
                let display = text.range(of: #"display\s*\{[^}]*\}"#, options: .regularExpression),
                let part = text.range(of: #"name\s+device\s+[^}]*\}"#, options: .regularExpression),
                panel.width > 0, panel.height > 0,
                Self.value("width", in: text[display]) == panel.width,
                Self.value("height", in: text[display]) == panel.height,
                let x = Self.value("x", in: text[part]), let y = Self.value("y", in: text[part])
            else { return nil }
            screen = CGRect(origin: CGPoint(x: x, y: y), size: panel)
            radius = Self.value("corner_radius", in: text[display])
            hasMask = text.range(of: #"foreground\s*\{[^}]*\bmask\s+mask\.webp\b"#,
                                 options: .regularExpression) != nil
            if !hasMask && text.contains("foreground") { return nil }
        }

        private static func value(_ name: String, in block: Substring) -> CGFloat? {
            let fields = block.split(whereSeparator: \.isWhitespace)
            guard let index = fields.firstIndex(of: Substring(name)), index + 1 < fields.count,
                let result = Int(fields[index + 1]), (0...8192).contains(result) else { return nil }
            return CGFloat(result)
        }
    }
}
