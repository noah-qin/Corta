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
import Synchronization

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

/// Official Google / Android Studio device skin geometry parsed from a
/// skin directory's `layout` file plus its `back.webp` / `mask.webp` assets.
nonisolated struct SimulatorOfficialSkin: Sendable, Equatable {
    let backgroundImagePath: String
    let maskImagePath: String?
    /// Normalized portrait layout size (`width <= height`).
    let layoutSize: CGSize
    /// Normalized portrait screen rect inside `layoutSize`.
    let screenRect: CGRect
    /// Screen corner radius in `layoutSize` pixels.
    let screenCornerRadius: CGFloat
    /// True when the source skin layout/images are landscape (e.g. Pixel Tablet)
    /// and must be rotated 90° CCW to align with portrait-space mockup rendering.
    let rotateImagesCCW: Bool
}

/// Universal hardware geometry and bezel button layout for any iPhone or iPad
/// simulator, parsed directly from Apple's `.simdevicetype` plists and
/// `.devicechrome` JSON — zero hardcoded device model names.
nonisolated struct SimulatorDeviceChromeProfile: Sendable, Equatable {
    let logicalScreenSize: CGSize
    let screenCornerRadiusPoints: CGFloat
    let bezelRatio: CGFloat
    let isTablet: Bool
    let buttons: [SimulatorHardwareButtonSpec]
    var officialSkin: SimulatorOfficialSkin? = nil

    var screenRadiusRatio: CGFloat {
        let shortEdge = max(1, min(logicalScreenSize.width, logicalScreenSize.height))
        return max(0, min(screenCornerRadiusPoints / shortEdge, 0.22))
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
        bezelRatio: 0.028,
        isTablet: true,
        buttons: fallbackButtons(isTablet: true))

    static func fallbackButtons(isTablet: Bool) -> [SimulatorHardwareButtonSpec] {
        if isTablet {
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
}

/// Resolves and caches `SimulatorDeviceChromeProfile` instances from Apple's
/// installed `.simdevicetype` and `DeviceKit/Chrome/*.devicechrome` bundles.
nonisolated enum SimulatorDeviceChrome {
    private static let chromeIdentifierPrefix = "com.apple.dt.devicekit.chrome."
    private static let cache = Mutex<[String: SimulatorDeviceChromeProfile]>([:])

    /// Resolves the universal chrome profile for the specified simulator.
    /// Safe to call from any thread; results are cached by `.simdevicetype` bundle path.
    static func resolve(
        udid: String?,
        deviceTypeIdentifier: String?,
        bundlePathHint: String? = nil
    ) -> SimulatorDeviceChromeProfile {
        if let udid, AndroidEmulatorManager.isAndroidUDID(udid) {
            return resolveAndroid(udid: udid)
        }
        let resolvedBundlePath: String? = {
            if let bundlePathHint, !bundlePathHint.isEmpty {
                return bundlePathHint
            }
            if let deviceTypeIdentifier,
                let cachedPath = SimctlManager.bundlePath(forDeviceTypeIdentifier: deviceTypeIdentifier)
            {
                return cachedPath
            }
            if let udid,
                let runtimeTypeID = SimctlManager.deviceTypeIdentifier(for: udid),
                let cachedPath = SimctlManager.bundlePath(forDeviceTypeIdentifier: runtimeTypeID)
            {
                return cachedPath
            }
            if let udid,
                let path = SimulatorHIDBridge.shared.deviceTypeBundlePath(for: udid)
            {
                return path
            }
            return nil
        }()

        guard let bundlePath = resolvedBundlePath else {
            return .defaultPhone
        }

        if let cached = cache.withLock({ $0[bundlePath] }) {
            return cached
        }

        let resourcesURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
            .appendingPathComponent("Contents/Resources", isDirectory: true)
        let capabilitiesData = try? Data(contentsOf: resourcesURL.appendingPathComponent("capabilities.plist"))
        let profileData = try? Data(contentsOf: resourcesURL.appendingPathComponent("profile.plist"))

        let chromeIdentifier = extractChromeIdentifier(
            capabilitiesPlistData: capabilitiesData,
            profilePlistData: profileData)
        let chromeBundleURL = chromeIdentifier.flatMap { locateChromeBundle(identifier: $0) }

        let resolved = parseProfile(
            capabilitiesPlistData: capabilitiesData,
            profilePlistData: profileData,
            chromeBundleURL: chromeBundleURL) ?? .defaultPhone

        cache.withLock { $0[bundlePath] = resolved }
        return resolved
    }

    static func resolveAndroid(udid: String) -> SimulatorDeviceChromeProfile {
        let meta = AndroidEmulatorManager.metadata(for: udid)
        let widthPx = CGFloat(meta?.lcdWidth ?? 1080)
        let heightPx = CGFloat(meta?.lcdHeight ?? 2400)
        let density = max(1, CGFloat(meta?.lcdDensity ?? 420))
        let dpWidth = widthPx * 160.0 / density
        let dpHeight = heightPx * 160.0 / density
        let isTablet = meta?.isTablet ?? false

        let shortDp = min(dpWidth, dpHeight)
        let longDp = max(dpWidth, dpHeight)
        let buttons: [SimulatorHardwareButtonSpec] = [
            SimulatorHardwareButtonSpec(
                id: "volume-up",
                accessibilityTitle: "Volume Up",
                edge: .right,
                alignment: .leading,
                offsetPoints: longDp * 0.22,
                lengthPoints: isTablet ? 46 : 42,
                usagePage: 12,
                usage: 233),
            SimulatorHardwareButtonSpec(
                id: "volume-down",
                accessibilityTitle: "Volume Down",
                edge: .right,
                alignment: .leading,
                offsetPoints: longDp * 0.22 + (isTablet ? 56 : 52),
                lengthPoints: isTablet ? 46 : 42,
                usagePage: 12,
                usage: 234),
            SimulatorHardwareButtonSpec(
                id: "power",
                accessibilityTitle: "Power",
                edge: .right,
                alignment: .leading,
                offsetPoints: longDp * 0.22 + (isTablet ? 124 : 114),
                lengthPoints: isTablet ? 52 : 56,
                usagePage: 12,
                usage: 48),
        ]

        let officialSkin = resolveOfficialAndroidSkin(meta: meta)
        let screenCornerRadiusPoints: CGFloat = {
            if let officialSkin, officialSkin.screenRect.width > 0 {
                return officialSkin.screenCornerRadius * (shortDp / officialSkin.screenRect.width)
            }
            return isTablet ? 20 : 34
        }()

        return SimulatorDeviceChromeProfile(
            logicalScreenSize: CGSize(width: max(1, shortDp), height: max(1, longDp)),
            screenCornerRadiusPoints: screenCornerRadiusPoints,
            bezelRatio: isTablet ? 0.030 : 0.028,
            isTablet: isTablet,
            buttons: buttons,
            officialSkin: officialSkin)
    }

    /// Parses Google's official Android Studio / SDK skin `layout` brace-block
    /// format and normalizes landscape skins 90° CCW into portrait space.
    static func parseAndroidSkinLayout(_ text: String, skinDirectory: URL) -> SimulatorOfficialSkin? {
        var stack: [String] = []
        var pendingBlockName: String?
        var values: [String: [String: String]] = [:]

        func currentPath() -> String {
            stack.joined(separator: ".")
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            var line = trimmed
            while let openBrace = line.firstIndex(of: "{") {
                let prefix = line[..<openBrace].trimmingCharacters(in: .whitespaces)
                if !prefix.isEmpty {
                    stack.append(prefix)
                } else if let pending = pendingBlockName {
                    stack.append(pending)
                    pendingBlockName = nil
                }
                line = line[line.index(after: openBrace)...].trimmingCharacters(in: .whitespaces)
            }
            while line.hasPrefix("}") {
                if !stack.isEmpty { stack.removeLast() }
                line = line.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty else { continue }
            let trailingClose = line.hasSuffix("}")
            if trailingClose {
                line = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
            }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if parts.count == 1 {
                pendingBlockName = parts[0]
            } else if parts.count >= 2 {
                let path = currentPath()
                values[path, default: [:]][parts[0]] = parts.dropFirst().joined(separator: " ")
            }
            if trailingClose && !stack.isEmpty {
                stack.removeLast()
            }
        }

        guard let display = values["parts.device.display"],
            let dispW = Double(display["width"] ?? ""), dispW > 0,
            let dispH = Double(display["height"] ?? ""), dispH > 0
        else { return nil }
        let cornerRadius = CGFloat(Double(display["corner_radius"] ?? "") ?? 0)

        let fm = FileManager.default
        let backName = values["parts.portrait.background"]?["image"] ?? "back.webp"
        let backURL = skinDirectory.appendingPathComponent(backName)
        guard fm.fileExists(atPath: backURL.path) else { return nil }

        let maskURL: URL? = {
            if let explicitMask = values["parts.portrait.foreground"]?["mask"] {
                let url = skinDirectory.appendingPathComponent(explicitMask)
                if fm.fileExists(atPath: url.path) { return url }
            }
            let fallback = skinDirectory.appendingPathComponent("mask.webp")
            return fm.fileExists(atPath: fallback.path) ? fallback : nil
        }()

        let layoutPrefix: String? = if values["layouts.portrait"] != nil {
            "layouts.portrait"
        } else if values["layouts.landscape"] != nil {
            "layouts.landscape"
        } else {
            nil
        }
        guard let layoutPrefix,
            let layoutInfo = values[layoutPrefix],
            let layoutW = Double(layoutInfo["width"] ?? ""), layoutW > 0,
            let layoutH = Double(layoutInfo["height"] ?? ""), layoutH > 0
        else { return nil }

        var screenX: Double = (layoutW - dispW) * 0.5
        var screenY: Double = (layoutH - dispH) * 0.5
        for (path, dict) in values where path.hasPrefix("\(layoutPrefix).part") {
            if dict["name"] == "device" {
                if let x = Double(dict["x"] ?? "") { screenX = x }
                if let y = Double(dict["y"] ?? "") { screenY = y }
                break
            }
        }

        if layoutW > layoutH {
            // Normalize landscape skins (e.g., Pixel Tablet) 90° CCW into portrait space.
            return SimulatorOfficialSkin(
                backgroundImagePath: backURL.path,
                maskImagePath: maskURL?.path,
                layoutSize: CGSize(width: layoutH, height: layoutW),
                screenRect: CGRect(
                    x: screenY,
                    y: layoutW - screenX - dispW,
                    width: dispH,
                    height: dispW),
                screenCornerRadius: cornerRadius,
                rotateImagesCCW: true)
        }

        return SimulatorOfficialSkin(
            backgroundImagePath: backURL.path,
            maskImagePath: maskURL?.path,
            layoutSize: CGSize(width: layoutW, height: layoutH),
            screenRect: CGRect(x: screenX, y: screenY, width: dispW, height: dispH),
            screenCornerRadius: cornerRadius,
            rotateImagesCCW: false)
    }

    /// Resolves the best matching official Google / Android Studio device skin
    /// directly from the user's installed tools (zero bundled assets).
    static func resolveOfficialAndroidSkin(meta: AndroidAVDMetadata?) -> SimulatorOfficialSkin? {
        let fm = FileManager.default
        if let explicitPath = meta?.skinPath, explicitPath.hasPrefix("/") {
            let dir = URL(fileURLWithPath: explicitPath, isDirectory: true)
            let layoutURL = dir.appendingPathComponent("layout")
            if let text = try? String(contentsOf: layoutURL, encoding: .utf8),
                let skin = parseAndroidSkinLayout(text, skinDirectory: dir)
            {
                return skin
            }
        }

        var skinRoots: [URL] = [
            URL(fileURLWithPath: "/Applications/Android Studio.app/Contents/plugins/android/resources/device-art-resources", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/Android Studio.app/Contents/plugins/android/resources/device-art-resources", isDirectory: true),
        ]
        if let sdk = AndroidSDKLocator.locate() {
            skinRoots.append(sdk.sdkRoot.appendingPathComponent("skins", isDirectory: true))
        }

        let candidateNames = [meta?.skinName, meta?.deviceName]
            .compactMap { $0?.lowercased().replacingOccurrences(of: " ", with: "_") }
            .filter { !$0.isEmpty }

        for root in skinRoots where fm.fileExists(atPath: root.path) {
            for name in candidateNames {
                let dir = root.appendingPathComponent(name, isDirectory: true)
                let layoutURL = dir.appendingPathComponent("layout")
                if let text = try? String(contentsOf: layoutURL, encoding: .utf8),
                    let skin = parseAndroidSkinLayout(text, skinDirectory: dir)
                {
                    return skin
                }
            }
        }

        let isTablet = meta?.isTablet ?? false
        let lcdShort = Double(min(meta?.lcdWidth ?? 1080, meta?.lcdHeight ?? 2400))
        let lcdLong = Double(max(meta?.lcdWidth ?? 1080, meta?.lcdHeight ?? 2400))
        let targetRatio = lcdShort / max(1, lcdLong)

        let preferredOrder = isTablet
            ? ["pixel_tablet", "nexus_10"]
            : [
                "pixel_10_pro_xl",
                "pixel_10_pro",
                "pixel_10",
                "pixel_10a",
                "pixel_9_pro_xl",
                "pixel_9_pro",
                "pixel_9",
                "pixel_9a",
                "pixel_8_pro",
                "pixel_8",
            ]

        var bestSkin: SimulatorOfficialSkin?
        var bestScore = Double.infinity

        for root in skinRoots where fm.fileExists(atPath: root.path) {
            for folder in preferredOrder {
                let dir = root.appendingPathComponent(folder, isDirectory: true)
                let layoutURL = dir.appendingPathComponent("layout")
                guard let text = try? String(contentsOf: layoutURL, encoding: .utf8),
                    let skin = parseAndroidSkinLayout(text, skinDirectory: dir)
                else { continue }
                let skinW = Double(skin.screenRect.width)
                let skinH = Double(skin.screenRect.height)
                let skinRatio = skinW / max(1, skinH)
                let score = abs(skinRatio - targetRatio) * 10.0 + abs(skinW - lcdShort) / 10_000.0
                if score < bestScore {
                    bestScore = score
                    bestSkin = skin
                }
            }
            if bestSkin != nil { break }
        }

        return bestSkin
    }

    /// Pure parser for unit testing and runtime resolution.
    static func parseProfile(
        capabilitiesPlistData: Data?,
        profilePlistData: Data?,
        chromeBundleURL: URL?
    ) -> SimulatorDeviceChromeProfile? {
        let capabilitiesPlist = capabilitiesPlistData.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        let profilePlist = profilePlistData.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
        if capabilitiesPlist == nil && profilePlist == nil {
            return nil
        }

        let isTablet: Bool = {
            if let familyIDs = profilePlist?["supportedProductFamilyIDs"] as? [NSNumber],
                let primary = familyIDs.first?.intValue
            {
                return primary == 2
            }
            if let caps = capabilitiesPlist?["capabilities"] as? [String: Any],
                let idiom = caps["ArtworkTraits"] as? [String: Any],
                let name = idiom["ArtworkDeviceIdiom"] as? String
            {
                return name.lowercased() == "pad"
            }
            return false
        }()

        var logicalScreenSize = isTablet
            ? SimulatorDeviceChromeProfile.defaultTablet.logicalScreenSize
            : SimulatorDeviceChromeProfile.defaultPhone.logicalScreenSize
        var screenCornerRadiusPoints: CGFloat = isTablet ? 18 : 55

        if let caps = capabilitiesPlist?["capabilities"] as? [String: Any] {
            if let displays = caps["displays"] as? [[String: Any]] {
                let primaryDisplay = displays.first(where: {
                    ($0["screenID"] as? String) == "primary"
                        || ($0["displayType"] as? String) == "integrated"
                }) ?? displays.first
                if let primaryDisplay {
                    let scale = CGFloat((primaryDisplay["scale"] as? NSNumber)?.doubleValue ?? 2.0)
                    let safeScale = scale > 0 ? scale : 2.0
                    if let width = (primaryDisplay["width"] as? NSNumber)?.doubleValue,
                        let height = (primaryDisplay["height"] as? NSNumber)?.doubleValue,
                        width > 0, height > 0
                    {
                        logicalScreenSize = CGSize(
                            width: CGFloat(width) / safeScale,
                            height: CGFloat(height) / safeScale)
                    }
                    if let cornerRadius = (primaryDisplay["cornerRadiusUL"] as? NSNumber)?.doubleValue {
                        screenCornerRadiusPoints = CGFloat(max(0, cornerRadius))
                    } else {
                        screenCornerRadiusPoints = 0
                    }
                }
            }
            if screenCornerRadiusPoints == 0,
                let fallbackRadius = (caps["DeviceCornerRadius"] as? NSNumber)?.doubleValue,
                fallbackRadius > 0
            {
                screenCornerRadiusPoints = CGFloat(fallbackRadius)
            }
        }

        let shortEdge = max(1, min(logicalScreenSize.width, logicalScreenSize.height))
        var bezelRatio: CGFloat = isTablet ? 0.028 : 0.030
        var buttons: [SimulatorHardwareButtonSpec] = []

        if let chromeBundleURL {
            let chromeResources = chromeBundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            let chromeJSONURL = chromeResources.appendingPathComponent("chrome.json")
            if let jsonData = try? Data(contentsOf: chromeJSONURL),
                let chrome = try? JSONDecoder().decode(ChromeJSON.self, from: jsonData)
            {
                if let sizing = chrome.images?.sizing {
                    let paddingW = CGFloat(chrome.images?.devicePadding?.left ?? 0)
                    let paddingR = CGFloat(chrome.images?.devicePadding?.right ?? 0)
                    let rawLeft = max(0, CGFloat(sizing.leftWidth ?? 0) - paddingW)
                    let rawRight = max(0, CGFloat(sizing.rightWidth ?? 0) - paddingR)
                    let avg = (rawLeft + rawRight) * 0.5
                    if avg > 0 {
                        let computed = avg / shortEdge
                        bezelRatio = min(max(computed, 0.022), 0.048)
                    }
                }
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
                            measurePDFLongEdge(at: chromeResources.appendingPathComponent("\(imageName).pdf"))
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

        return SimulatorDeviceChromeProfile(
            logicalScreenSize: logicalScreenSize,
            screenCornerRadiusPoints: screenCornerRadiusPoints,
            bezelRatio: bezelRatio,
            isTablet: isTablet,
            buttons: buttons)
    }

    private static func extractChromeIdentifier(
        capabilitiesPlistData: Data?,
        profilePlistData: Data?
    ) -> String? {
        if let capabilitiesPlistData,
            let plist = try? PropertyListSerialization.propertyList(from: capabilitiesPlistData, format: nil) as? [String: Any],
            let caps = plist["capabilities"] as? [String: Any],
            let displays = caps["displays"] as? [[String: Any]]
        {
            let primary = displays.first(where: {
                ($0["screenID"] as? String) == "primary"
                    || ($0["displayType"] as? String) == "integrated"
            }) ?? displays.first
            if let identifier = primary?["chromeIdentifier"] as? String, !identifier.isEmpty {
                return identifier
            }
        }
        if let profilePlistData,
            let plist = try? PropertyListSerialization.propertyList(from: profilePlistData, format: nil) as? [String: Any],
            let identifier = plist["chromeIdentifier"] as? String, !identifier.isEmpty
        {
            return identifier
        }
        return nil
    }

    private static func locateChromeBundle(identifier: String) -> URL? {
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
        guard let data = try? Data(contentsOf: url),
            let text = String(data: data, encoding: .isoLatin1),
            let range = text.range(of: #"/MediaBox\s*\[\s*[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s+[0-9.-]+\s*\]"#, options: .regularExpression)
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

    private struct ChromeJSON: Decodable {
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
            struct Offsets: Decodable {
                struct Point: Decodable {
                    let x: Double?
                    let y: Double?
                }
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
}
