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

nonisolated extension SimulatorDeviceChrome {
    static func parseChromeMetadata(
        chromeBundleURL: URL?,
        logicalSize: CGSize,
        isTablet: Bool
    ) -> (bezelRatio: CGFloat, buttons: [SimulatorHardwareButtonSpec]) {
        let shortEdge = max(1, min(logicalSize.width, logicalSize.height))
        var bezelRatio: CGFloat = isTablet ? 0.026 : 0.030
        var buttons: [SimulatorHardwareButtonSpec] = []

        if let chromeBundleURL {
            let resources = chromeBundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            let chromeJSONURL = resources.appendingPathComponent("chrome.json")
            if let jsonData = try? Data(contentsOf: chromeJSONURL),
                let chrome = try? JSONDecoder().decode(ChromeJSON.self, from: jsonData)
            {
                bezelRatio = bezel(for: chrome, shortEdge: shortEdge, isTablet: isTablet) ?? bezelRatio
                if let inputs = chrome.inputs {
                    for input in inputs {
                        guard input.onTop != true,
                            let name = input.name,
                            let anchorRaw = input.anchor?.lowercased(),
                            let edge = SimulatorHardwareButtonSpec.Edge(rawValue: anchorRaw),
                            let usagePage = input.usagePage,
                            let usage = input.usage
                        else { continue }
                        let alignment = SimulatorHardwareButtonSpec.Alignment(
                            rawValue: (input.align ?? "leading").lowercased()) ?? .leading
                        let normal = input.offsets?.normal
                        let offsetPoints: CGFloat = switch edge {
                        case .left, .right: CGFloat(normal?.y ?? 0)
                        case .top, .bottom: CGFloat(normal?.x ?? 0)
                        }
                        let measuredLength = input.image.flatMap { imageName in
                            measurePDFLongEdge(at: resources.appendingPathComponent("\(imageName).pdf"))
                        }
                        let lengthPoints = measuredLength ?? fallbackButtonLength(name: name)
                        buttons.append(SimulatorHardwareButtonSpec(
                            id: name,
                            accessibilityTitle: input.accessibilityTitle ?? name,
                            edge: edge,
                            alignment: alignment,
                            offsetPoints: offsetPoints,
                            lengthPoints: lengthPoints,
                            usagePage: usagePage,
                            usage: usage))
                    }
                }
            }
        }

        if buttons.isEmpty {
            buttons = SimulatorDeviceChromeProfile.fallbackButtons(isTablet: isTablet)
        }

        return (bezelRatio, buttons)
    }

    private static func bezel(for chrome: ChromeJSON, shortEdge: CGFloat, isTablet: Bool) -> CGFloat? {
        if let sizing = chrome.images?.sizing {
            let paddingW = CGFloat(chrome.images?.devicePadding?.left ?? 0)
            let paddingR = CGFloat(chrome.images?.devicePadding?.right ?? 0)
            let rawLeft = max(0, CGFloat(sizing.leftWidth ?? 0) - paddingW)
            let rawRight = max(0, CGFloat(sizing.rightWidth ?? 0) - paddingR)
            let avg = (rawLeft + rawRight) * 0.5
            if avg > 0 {
                let computed = avg / shortEdge
                let upperBound: CGFloat = isTablet ? 0.030 : 0.036
                return min(max(computed, 0.022), upperBound)
            }
        }
        return nil
    }

    static func bundleMatches(_ url: URL, identifier: String) -> Bool {
        let shortName = identifier.hasPrefix(chromeIdentifierPrefix)
            ? String(identifier.dropFirst(chromeIdentifierPrefix.count))
            : identifier
        return url.lastPathComponent == "\(shortName).devicechrome"
    }

    static func locateChromeBundle(identifier: String) -> URL? {
        let shortName: String
        if identifier.hasPrefix(chromeIdentifierPrefix) {
            shortName = String(identifier.dropFirst(chromeIdentifierPrefix.count))
        } else {
            shortName = identifier
        }
        let bundleName = "\(shortName).devicechrome"
        let devDir = SimulatorHIDBridge.resolveDeveloperDirectory()
        let candidates = [
            "/Library/Developer/DeviceKit/Chrome/\(bundleName)",
            URL(fileURLWithPath: devDir)
                .deletingLastPathComponent()
                .appendingPathComponent("SharedFrameworks/DeviceKit.framework/Resources/Chrome/\(bundleName)").path,
        ]
        for candidate in candidates {
            let chromeJSON = URL(fileURLWithPath: candidate)
                .appendingPathComponent("Contents/Resources/chrome.json").path
            if FileManager.default.fileExists(atPath: chromeJSON) {
                return URL(fileURLWithPath: candidate, isDirectory: true)
            }
        }
        return nil
    }

    private static func measurePDFLongEdge(at url: URL) -> CGFloat? {
        if let doc = CGPDFDocument(url as CFURL),
            let page = doc.page(at: 1)
        {
            let box = page.getBoxRect(.mediaBox)
            let longest = max(abs(box.width), abs(box.height))
            if longest > 0 { return longest }
        }
        guard let data = try? Data(contentsOf: url),
            let text = String(data: data, encoding: .isoLatin1),
            let range = text.range(
                of: #"/MediaBox\s*\[\s*[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s*\]"#,
                options: .regularExpression)
        else { return nil }
        let matched = String(text[range])
        let numbers = matched
            .split(whereSeparator: { !($0.isNumber || $0 == "." || $0 == "-") })
            .compactMap { Double($0) }
        guard numbers.count == 4 else { return nil }
        let width = abs(numbers[2] - numbers[0])
        let height = abs(numbers[3] - numbers[1])
        let longest = max(width, height)
        return longest > 0 ? CGFloat(longest) : nil
    }

    private static func fallbackButtonLength(name: String) -> CGFloat {
        let lowered = name.lowercased()
        if lowered.contains("power") { return 96 }
        if lowered.contains("volume") { return 60 }
        return 34
    }
}

nonisolated private struct ChromeJSON: Decodable {
    struct Images: Decodable {
        struct Sizing: Decodable {
            let leftWidth: Double?
            let rightWidth: Double?
            let topHeight: Double?
            let bottomHeight: Double?
        }
        struct Padding: Decodable {
            let top: Double?
            let left: Double?
            let bottom: Double?
            let right: Double?
        }
        let sizing: Sizing?
        let devicePadding: Padding?
    }

    struct Input: Decodable {
        struct Point: Decodable {
            let x: Double?
            let y: Double?
        }
        struct Offsets: Decodable {
            let normal: Point?
        }
        let name: String?
        let accessibilityTitle: String?
        let usagePage: UInt32?
        let usage: UInt32?
        let image: String?
        let onTop: Bool?
        let anchor: String?
        let align: String?
        let offsets: Offsets?
    }

    let images: Images?
    let inputs: [Input]?
}
