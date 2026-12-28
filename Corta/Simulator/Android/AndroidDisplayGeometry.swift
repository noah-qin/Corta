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

/// Android reports the native panel even after rotating the guest. A safe
/// inset or bounding box includes padding and is not a camera outline.
nonisolated struct AndroidDisplayGeometry: Equatable, Sendable {
    var corners: SimulatorCornerRadii?
    var camera: CGRect?

    var activePanel: CGSize?
    var displayID: UInt64?
    var supportedSizes: [CGSize] = []

    func supports(_ size: CGSize) -> Bool {
        supportedSizes.isEmpty || supportedSizes.contains(size)
            || supportedSizes.contains(CGSize(width: size.height, height: size.width))
    }

    static func parse(_ dump: String, panel: CGSize) -> Self? {
        let screens = dump.split(separator: "\n").filter {
            $0.contains("DisplayDeviceInfo{") && $0.contains("uniqueId=\"local:")
        }
        guard let first = screens.first else {
            return AndroidEmulatorManager.parseDisplayCornerRadii(from: dump).map { Self(corners: $0) }
        }
        if screens.count == 1 {
            var geometry = read(String(first), panel: panel)
            geometry.supportedSizes = first.matches(of: /width=(\d+),\s*height=(\d+),\s*fps=/)
                .prefix(64).compactMap { match in
                    guard let width = Int(match.1), let height = Int(match.2),
                          (1...8192).contains(width), (1...8192).contains(height) else { return nil }
                    return CGSize(width: width, height: height)
                }
            if let match = first.firstMatch(of: /uniqueId="local:[^"]+",\s*(\d+) x (\d+),/),
                let width = Int(match.1), let height = Int(match.2),
                (1...8192).contains(width), (1...8192).contains(height) {
                geometry.activePanel = CGSize(width: width, height: height)
            }
            return geometry
        }
        let powered = screens.filter { $0.contains("state ON,") && !$0.contains("committedState OFF") }
        guard powered.count == 1, let info = powered.first,
            let start = info.range(of: "uniqueId=\"local:")?.upperBound,
            let end = info[start...].firstIndex(of: "\""), let id = UInt64(info[start..<end])
        else { return nil }
        let fields = info[end...].split(separator: ",", maxSplits: 2)
        guard fields.count == 3 else { return nil }
        let pixels = fields[1].split(whereSeparator: \.isWhitespace)
        guard pixels.count == 3, pixels[1] == "x", let w = Int(pixels[0]), let h = Int(pixels[2]),
            (1...8192).contains(w), (1...8192).contains(h) else { return nil }
        let size = CGSize(width: w, height: h)
        var geometry = read(String(info), panel: size)
        geometry.activePanel = size
        geometry.displayID = id
        return geometry
    }

    private static func read(_ info: String, panel: CGSize) -> Self {
        Self(corners: AndroidEmulatorManager.parseDisplayCornerRadii(from: info),
             camera: cameraRect(info, panel: panel))
    }

    private static func cameraRect(_ info: String, panel: CGSize) -> CGRect? {
        guard panel.width > 0, panel.height > 0, panel.width <= 8192, panel.height <= 8192,
            info.contains("displayWidth=\(Int(panel.width)) displayHeight=\(Int(panel.height)) "),
            let start = info.range(of: "cutoutSpec={")?.upperBound,
            let end = info[start...].firstIndex(of: "}"), info.distance(from: start, to: end) <= 256,
            info[end...].hasPrefix("} rotation={0} scale={1.0} physicalPixelDisplaySizeRatio={1.0}") else { return nil }
        // Recognize only a closed circle made of two relative semicircles.
        // Unknown SVG paths, notches and compound cutouts remain unobstructed.
        var spec = String(info[start..<end]).trimmingCharacters(in: .whitespaces)
        let leftOrigin = spec.hasSuffix("@left")
        if leftOrigin { spec.removeLast(5) }
        let fields = spec.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        guard fields.count == 19, fields[0].lowercased() == "m", fields[3] == "a",
            fields[18].lowercased() == "z", let x = Double(fields[1]), let y = Double(fields[2]),
            let radius = Double(fields[4]), radius > 0, radius <= min(panel.width, panel.height) * 0.06,
            let delta = Double(fields[9]), abs(delta) == radius * 2,
            Double(fields[10]) == 0, Double(fields[16]) == -delta, Double(fields[17]) == 0,
            fields[8] == fields[15], ["0", "1"].contains(fields[8]),
            [4, 5, 11, 12].allSatisfy({ Double(fields[$0]) == radius }),
            [6, 7, 13, 14].allSatisfy({ Double(fields[$0]) == 0 }) else { return nil }
        let center = (leftOrigin ? 0 : panel.width / 2) + x + delta / 2
        let rect = CGRect(x: center - radius, y: y - radius, width: radius * 2, height: radius * 2)
        guard rect.minX >= 0, rect.maxX <= panel.width, rect.minY > 0,
            rect.maxY <= min(panel.width, panel.height) * 0.16 else { return nil }
        return rect
    }
}
