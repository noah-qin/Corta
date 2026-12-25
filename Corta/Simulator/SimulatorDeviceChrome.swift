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

/// Display geometry and bezel button layout for one integrated screen on a
/// simulator (a foldable like iPhone Duo exposes two separate displays).
nonisolated struct SimulatorDisplaySpec: Sendable, Equatable {
    let screenID: Int
    let pixelSize: CGSize
    let logicalSize: CGSize
    let cornerRadii: SimulatorCornerRadii
    let bezelRatio: CGFloat
    let buttons: [SimulatorHardwareButtonSpec]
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
    /// Baked-in rounded corner radii reported by the Android display (or skin
    /// layout hint prior to live `dumpsys display`), in natural panel pixels.
    var androidCornerRadiiPixels: SimulatorCornerRadii? = nil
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
                buttons: buttons)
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

    /// Fast in-memory lookup for previously resolved iOS chrome profiles with
    /// zero disk I/O. Returns `nil` for Android or uncached device types.
    static func cachedProfile(
        udid: String?,
        deviceTypeIdentifier: String?
    ) -> SimulatorDeviceChromeProfile? {
        if let udid, AndroidEmulatorManager.isAndroidUDID(udid) {
            return nil
        }
        let bundlePath: String? = {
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
            return nil
        }()
        guard let bundlePath else { return nil }
        return cache.withLock { $0[bundlePath] }
    }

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

        let resolved = parseProfile(
            capabilitiesPlistData: capabilitiesData,
            profilePlistData: profileData,
            chromeBundleURL: nil,
            deviceResourcesURL: resourcesURL) ?? .defaultPhone

        cache.withLock { $0[bundlePath] = resolved }
        return resolved
    }

    /// Android uses a clean procedural bezel driven strictly by the live panel
    /// geometry and never synthesizes hardware bezel buttons.
    static func resolveAndroid(udid: String) -> SimulatorDeviceChromeProfile {
        let meta = AndroidEmulatorManager.metadata(for: udid)
        let panel = AndroidEmulatorManager.panelSize(for: udid)
        let density = max(1, CGFloat(meta?.lcdDensity ?? 420))
        let isTablet = meta?.isTablet ?? false
        let cornerRadii = AndroidEmulatorManager.cachedDisplayCornerRadii(for: udid)
            ?? readSkinCornerRadiusPixels(skinPath: meta?.skinPath)

        return SimulatorDeviceChromeProfile(
            logicalScreenSize: CGSize(
                width: max(1, panel.width * 160 / density), height: max(1, panel.height * 160 / density)),
            screenCornerRadiusPoints: 0,
            bezelRatio: isTablet ? 0.024 : 0.028,
            isTablet: isTablet,
            buttons: [],
            androidPanelSize: panel,
            androidCornerRadiiPixels: cornerRadii)
    }

    private static func readSkinCornerRadiusPixels(skinPath: String?) -> SimulatorCornerRadii? {
        guard let skinPath, skinPath.hasPrefix("/") else { return nil }
        let layoutURL = URL(fileURLWithPath: skinPath, isDirectory: true).appendingPathComponent("layout")
        guard let text = try? String(contentsOf: layoutURL, encoding: .utf8),
            let range = text.range(of: #"corner_radius\s+([0-9]+(?:\.[0-9]+)?)"#, options: .regularExpression)
        else { return nil }
        let numberText = text[range].split(whereSeparator: { !$0.isNumber && $0 != "." }).first
        guard let value = numberText.flatMap({ Double($0) }), value > 0 else { return nil }
        return .uniform(CGFloat(value))
    }

    /// Pure parser for unit testing and runtime resolution.
    static func parseProfile(
        capabilitiesPlistData: Data?,
        profilePlistData: Data?,
        chromeBundleURL: URL?,
        deviceResourcesURL: URL? = nil
    ) -> SimulatorDeviceChromeProfile? {
        _ = deviceResourcesURL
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

        let defaultLogical = isTablet
            ? SimulatorDeviceChromeProfile.defaultTablet.logicalScreenSize
            : SimulatorDeviceChromeProfile.defaultPhone.logicalScreenSize
        let profileChromeID = (profilePlist?["chromeIdentifier"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        }
        let caps = capabilitiesPlist?["capabilities"] as? [String: Any]
        let fallbackRadius = CGFloat(max(0, (caps?["DeviceCornerRadius"] as? NSNumber)?.doubleValue ?? 0))

        var integratedDisplays: [[String: Any]] = []
        if let rawDisplays = caps?["displays"] as? [[String: Any]] {
            integratedDisplays = rawDisplays.filter { display in
                let screenID = display["screenID"] as? String
                let displayType = display["displayType"] as? String
                return screenID == "primary" || displayType == "integrated"
            }
            if integratedDisplays.isEmpty, let first = rawDisplays.first {
                integratedDisplays = [first]
            }
        }

        var parsedDisplays: [SimulatorDisplaySpec] = []
        if !integratedDisplays.isEmpty {
            for (index, displayDict) in integratedDisplays.enumerated() {
                let screenID = (displayDict["screenID"] as? NSNumber)?.intValue ?? (index + 1)
                let scale = CGFloat((displayDict["scale"] as? NSNumber)?.doubleValue ?? 2.0)
                let safeScale = scale > 0 ? scale : 2.0
                let pixelWidth = (displayDict["width"] as? NSNumber)?.doubleValue ?? 0
                let pixelHeight = (displayDict["height"] as? NSNumber)?.doubleValue ?? 0
                let pixelSize: CGSize
                let logicalSize: CGSize
                if pixelWidth > 0, pixelHeight > 0 {
                    pixelSize = CGSize(width: pixelWidth, height: pixelHeight)
                    logicalSize = CGSize(
                        width: CGFloat(pixelWidth) / safeScale,
                        height: CGFloat(pixelHeight) / safeScale)
                } else {
                    logicalSize = defaultLogical
                    pixelSize = CGSize(width: defaultLogical.width * safeScale, height: defaultLogical.height * safeScale)
                }

                let cornerRadii = parseCornerRadii(displayDict: displayDict, fallbackRadius: fallbackRadius)
                let displayChromeID = (displayDict["chromeIdentifier"] as? String).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? profileChromeID

                let resolvedChromeURL: URL? = {
                    if let displayChromeID,
                        let explicit = chromeBundleURL,
                        bundleMatches(explicit, identifier: displayChromeID)
                    {
                        return explicit
                    }
                    if let displayChromeID, let located = locateChromeBundle(identifier: displayChromeID) {
                        return located
                    }
                    return chromeBundleURL
                }()

                let (bezelRatio, buttons) = parseChromeMetadata(
                    chromeBundleURL: resolvedChromeURL,
                    logicalSize: logicalSize,
                    isTablet: isTablet)

                parsedDisplays.append(SimulatorDisplaySpec(
                    screenID: screenID,
                    pixelSize: pixelSize,
                    logicalSize: logicalSize,
                    cornerRadii: cornerRadii,
                    bezelRatio: bezelRatio,
                    buttons: buttons))
            }
        } else {
            let resolvedChromeURL = chromeBundleURL ?? profileChromeID.flatMap { locateChromeBundle(identifier: $0) }
            let (bezelRatio, buttons) = parseChromeMetadata(
                chromeBundleURL: resolvedChromeURL,
                logicalSize: defaultLogical,
                isTablet: isTablet)
            let initialRadius = fallbackRadius > 0 ? fallbackRadius : (isTablet ? 18 : 55)
            parsedDisplays = [
                SimulatorDisplaySpec(
                    screenID: 1,
                    pixelSize: defaultLogical,
                    logicalSize: defaultLogical,
                    cornerRadii: .uniform(initialRadius),
                    bezelRatio: bezelRatio,
                    buttons: buttons)
            ]
        }

        let primary = parsedDisplays[0]
        return SimulatorDeviceChromeProfile(
            logicalScreenSize: primary.logicalSize,
            screenCornerRadiusPoints: primary.cornerRadii.topLeading,
            bezelRatio: primary.bezelRatio,
            isTablet: isTablet,
            buttons: primary.buttons,
            displays: parsedDisplays)
    }

    private static func parseCornerRadii(
        displayDict: [String: Any],
        fallbackRadius: CGFloat
    ) -> SimulatorCornerRadii {
        let ul = (displayDict["cornerRadiusUL"] as? NSNumber)?.doubleValue
        let ur = (displayDict["cornerRadiusUR"] as? NSNumber)?.doubleValue
        let ll = (displayDict["cornerRadiusLL"] as? NSNumber)?.doubleValue
        let lr = (displayDict["cornerRadiusLR"] as? NSNumber)?.doubleValue

        if ul != nil || ur != nil || ll != nil || lr != nil {
            let base = ul ?? ur ?? ll ?? lr ?? 0
            return SimulatorCornerRadii(
                topLeading: CGFloat(max(0, ul ?? base)),
                topTrailing: CGFloat(max(0, ur ?? base)),
                bottomLeading: CGFloat(max(0, ll ?? base)),
                bottomTrailing: CGFloat(max(0, lr ?? base)))
        }
        return .uniform(fallbackRadius)
    }

    private static func parseChromeMetadata(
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
                if let sizing = chrome.images?.sizing {
                    let paddingW = CGFloat(chrome.images?.devicePadding?.left ?? 0)
                    let paddingR = CGFloat(chrome.images?.devicePadding?.right ?? 0)
                    let rawLeft = max(0, CGFloat(sizing.leftWidth ?? 0) - paddingW)
                    let rawRight = max(0, CGFloat(sizing.rightWidth ?? 0) - paddingR)
                    let avg = (rawLeft + rawRight) * 0.5
                    if avg > 0 {
                        let computed = avg / shortEdge
                        let upperBound: CGFloat = isTablet ? 0.030 : 0.036
                        bezelRatio = min(max(computed, 0.022), upperBound)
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

    private static func bundleMatches(_ url: URL, identifier: String) -> Bool {
        let shortName = identifier.hasPrefix(chromeIdentifierPrefix)
            ? String(identifier.dropFirst(chromeIdentifierPrefix.count))
            : identifier
        return url.lastPathComponent == "\(shortName).devicechrome"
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
