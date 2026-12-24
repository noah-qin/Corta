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
    /// DeviceKit button art, loaded at runtime from the installed chrome bundle.
    var imagePath: String? = nil
    var imageDownPath: String? = nil
    var imageSize: CGSize = .zero
    /// Top-left origin of the button art inside the official chrome canvas.
    var canvasOrigin: CGPoint? = nil
    var rolloverOrigin: CGPoint? = nil
    var drawsOnTop: Bool = false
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
    var androidSkin: AndroidDeviceSkin? = nil
    /// The Android panel in its natural orientation, in pixels.
    var androidPanelSize: CGSize = .zero
    var officialAppleChrome: SimulatorOfficialAppleChrome? = nil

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
            chromeBundleURL: chromeBundleURL,
            deviceResourcesURL: resourcesURL) ?? .defaultPhone

        cache.withLock { $0[bundlePath] = resolved }
        return resolved
    }

    static func resolveAndroid(udid: String) -> SimulatorDeviceChromeProfile {
        let meta = AndroidEmulatorManager.metadata(for: udid)
        let panel = AndroidEmulatorManager.panelSize(for: udid)
        let density = max(1, CGFloat(meta?.lcdDensity ?? 420))
        let isTablet = meta?.isTablet ?? false
        let skin = AndroidDeviceSkin.resolve(
            panel: panel,
            skinPath: meta?.skinPath,
            names: [meta?.skinName, meta?.deviceName].compactMap { $0 },
            roots: AndroidDeviceSkin.searchRoots(sdkRoot: AndroidSDKLocator.locate()?.sdkRoot))

        return SimulatorDeviceChromeProfile(
            logicalScreenSize: CGSize(
                width: max(1, panel.width * 160 / density), height: max(1, panel.height * 160 / density)),
            screenCornerRadiusPoints: isTablet ? 20 : 34,
            bezelRatio: isTablet ? 0.030 : 0.028,
            isTablet: isTablet,
            buttons: [],
            androidSkin: skin,
            androidPanelSize: panel)
    }

    /// Pure parser for unit testing and runtime resolution.
    static func parseProfile(
        capabilitiesPlistData: Data?,
        profilePlistData: Data?,
        chromeBundleURL: URL?,
        deviceResourcesURL: URL? = nil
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
        var officialAppleChrome: SimulatorOfficialAppleChrome?
        var chromeInputs: [ChromeJSON.Input] = []

        if let chromeBundleURL {
            let resources = chromeBundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            let chromeJSONURL = resources.appendingPathComponent("chrome.json")
            if let jsonData = try? Data(contentsOf: chromeJSONURL),
                let chrome = try? JSONDecoder().decode(ChromeJSON.self, from: jsonData)
            {
                chromeInputs = chrome.inputs ?? []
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
                officialAppleChrome = makeOfficialAppleChrome(
                    chrome: chrome,
                    chromeResources: resources,
                    logicalScreenSize: logicalScreenSize,
                    screenCornerRadiusPoints: screenCornerRadiusPoints,
                    profilePlistData: profilePlistData,
                    deviceResourcesURL: deviceResourcesURL)
                if let inputs = chrome.inputs {
                    for input in inputs {
                        guard let name = input.name,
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
                        let imageURL = input.image.map { resources.appendingPathComponent("\($0).pdf") }
                        let imageDownURL = input.imageDown.map { resources.appendingPathComponent("\($0).pdf") }
                        let imageSize = imageURL.flatMap { SimulatorAppleChromeRasterizer.pdfSize(at: $0.path) } ?? .zero
                        let measuredLength = imageSize == .zero
                            ? input.image.flatMap { imageName in
                                measurePDFLongEdge(at: resources.appendingPathComponent("\(imageName).pdf"))
                            }
                            : max(imageSize.width, imageSize.height)
                        let lengthPoints = measuredLength ?? fallbackButtonLength(name: name)
                        var spec = SimulatorHardwareButtonSpec(
                            id: name,
                            accessibilityTitle: input.accessibilityTitle ?? name,
                            edge: edge,
                            alignment: alignment,
                            offsetPoints: offsetPoints,
                            lengthPoints: lengthPoints,
                            usagePage: usagePage,
                            usage: usage)
                        if let imageURL, FileManager.default.fileExists(atPath: imageURL.path) {
                            spec.imagePath = imageURL.path
                        }
                        if let imageDownURL, FileManager.default.fileExists(atPath: imageDownURL.path) {
                            spec.imageDownPath = imageDownURL.path
                        }
                        spec.imageSize = imageSize
                        spec.drawsOnTop = input.onTop == true
                        buttons.append(spec)
                    }
                }
            }
        }

        if buttons.isEmpty {
            buttons = SimulatorDeviceChromeProfile.fallbackButtons(isTablet: isTablet)
        }

        if let chrome = officialAppleChrome {
            buttons = buttons.map { spec in
                var placed = spec
                if let input = chromeInputs.first(where: { $0.name == spec.id }) {
                    placed.canvasOrigin = buttonOrigin(
                        input: input,
                        imageSize: spec.imageSize == .zero
                            ? CGSize(width: spec.lengthPoints, height: spec.lengthPoints)
                            : spec.imageSize,
                        canvas: chrome.canvasSize,
                        rollover: false)
                    placed.rolloverOrigin = buttonOrigin(
                        input: input,
                        imageSize: spec.imageSize == .zero
                            ? CGSize(width: spec.lengthPoints, height: spec.lengthPoints)
                            : spec.imageSize,
                        canvas: chrome.canvasSize,
                        rollover: true)
                }
                return placed
            }
        }

        var profile = SimulatorDeviceChromeProfile(
            logicalScreenSize: logicalScreenSize,
            screenCornerRadiusPoints: screenCornerRadiusPoints,
            bezelRatio: bezelRatio,
            isTablet: isTablet,
            buttons: buttons)
        profile.officialAppleChrome = officialAppleChrome
        return profile
    }

    /// Builds the official DeviceKit canvas from a composite PDF or 9-slice
    /// parts. Returns `nil` when the installed chrome is incomplete so the
    /// synthetic fallback can still draw.
    private static func makeOfficialAppleChrome(
        chrome: ChromeJSON,
        chromeResources: URL,
        logicalScreenSize: CGSize,
        screenCornerRadiusPoints: CGFloat,
        profilePlistData: Data?,
        deviceResourcesURL: URL?
    ) -> SimulatorOfficialAppleChrome? {
        let images = chrome.images
        let sizing = images?.sizing
        let left = CGFloat(sizing?.leftWidth ?? 0)
        let right = CGFloat(sizing?.rightWidth ?? 0)
        let top = CGFloat(sizing?.topHeight ?? 0)
        let bottom = CGFloat(sizing?.bottomHeight ?? 0)
        guard left + right + top + bottom > 0 else { return nil }

        let compositePath: String? = {
            guard let name = images?.composite, !name.isEmpty else { return nil }
            let path = chromeResources.appendingPathComponent("\(name).pdf").path
            return FileManager.default.fileExists(atPath: path) ? path : nil
        }()

        let slice: SimulatorOfficialAppleChrome.Slice? = {
            guard let topLeft = images?.topLeft,
                let topName = images?.top,
                let topRight = images?.topRight,
                let leftName = images?.left,
                let rightName = images?.right,
                let bottomLeft = images?.bottomLeft,
                let bottomName = images?.bottom,
                let bottomRight = images?.bottomRight
            else { return nil }
            func pdf(_ name: String) -> String? {
                let path = chromeResources.appendingPathComponent("\(name).pdf").path
                return FileManager.default.fileExists(atPath: path) ? path : nil
            }
            guard let tl = pdf(topLeft), let t = pdf(topName), let tr = pdf(topRight),
                let l = pdf(leftName), let r = pdf(rightName),
                let bl = pdf(bottomLeft), let b = pdf(bottomName), let br = pdf(bottomRight)
            else { return nil }
            return SimulatorOfficialAppleChrome.Slice(
                topLeft: tl, top: t, topRight: tr, left: l, right: r,
                bottomLeft: bl, bottom: b, bottomRight: br)
        }()

        guard compositePath != nil || slice != nil else { return nil }

        let canvasSize: CGSize = {
            if let compositePath, let size = SimulatorAppleChromeRasterizer.pdfSize(at: compositePath) {
                return size
            }
            var width = logicalScreenSize.width + left + right
            var height = logicalScreenSize.height + top + bottom
            if let slice {
                let tl = SimulatorAppleChromeRasterizer.pdfSize(at: slice.topLeft) ?? .zero
                let tr = SimulatorAppleChromeRasterizer.pdfSize(at: slice.topRight) ?? .zero
                let bl = SimulatorAppleChromeRasterizer.pdfSize(at: slice.bottomLeft) ?? .zero
                let br = SimulatorAppleChromeRasterizer.pdfSize(at: slice.bottomRight) ?? .zero
                width = max(width, tl.width + tr.width)
                height = max(height, tl.height + bl.height, tr.height + br.height)
            }
            return CGSize(width: width, height: height)
        }()

        let screenX = left + (canvasSize.width - logicalScreenSize.width - left - right) / 2
        let screenY = top + (canvasSize.height - logicalScreenSize.height - top - bottom) / 2
        let screenRect = CGRect(
            x: screenX,
            y: screenY,
            width: logicalScreenSize.width,
            height: logicalScreenSize.height)

        let maskPath: String? = {
            guard let deviceResourcesURL,
                let profilePlistData,
                let plist = try? PropertyListSerialization.propertyList(from: profilePlistData, format: nil) as? [String: Any],
                let maskID = plist["framebufferMask"] as? String,
                !maskID.isEmpty
            else { return nil }
            let path = deviceResourcesURL.appendingPathComponent("\(maskID).pdf").path
            return FileManager.default.fileExists(atPath: path) ? path : nil
        }()

        return SimulatorOfficialAppleChrome(
            canvasSize: canvasSize,
            screenRect: screenRect,
            compositePDFPath: compositePath,
            slice: slice,
            framebufferMaskPath: maskPath,
            screenCornerRadiusPoints: screenCornerRadiusPoints)
    }

    /// Places a DeviceKit input in canvas points with a top-left origin.
    private static func buttonOrigin(
        input: ChromeJSON.Input,
        imageSize: CGSize,
        canvas: CGSize,
        rollover: Bool
    ) -> CGPoint {
        let offset = rollover ? (input.offsets?.rollover ?? input.offsets?.normal) : input.offsets?.normal
        let ox = CGFloat(offset?.x ?? 0)
        let oy = CGFloat(offset?.y ?? 0)
        let anchor = (input.anchor ?? "left").lowercased()
        let align = (input.align ?? "leading").lowercased()
        let width = max(1, imageSize.width)
        let height = max(1, imageSize.height)

        switch anchor {
        case "left":
            let y: CGFloat = switch align {
            case "trailing": canvas.height + oy - height
            case "center": canvas.height * 0.5 + oy - height * 0.5
            default: oy
            }
            return CGPoint(x: ox, y: y)
        case "right":
            let y: CGFloat = switch align {
            case "trailing": canvas.height + oy - height
            case "center": canvas.height * 0.5 + oy - height * 0.5
            default: oy
            }
            return CGPoint(x: canvas.width + ox - width, y: y)
        case "top":
            let x: CGFloat = switch align {
            case "trailing": canvas.width + ox - width
            case "center": canvas.width * 0.5 + ox - width * 0.5
            default: ox
            }
            return CGPoint(x: x, y: oy)
        default:
            let x: CGFloat = switch align {
            case "trailing": canvas.width + ox - width
            case "center": canvas.width * 0.5 + ox - width * 0.5
            default: ox
            }
            return CGPoint(x: x, y: canvas.height + oy - height)
        }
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
            let composite: String?
            let topLeft: String?
            let top: String?
            let topRight: String?
            let left: String?
            let right: String?
            let bottomLeft: String?
            let bottom: String?
            let bottomRight: String?
        }

        struct Input: Decodable {
            struct Offsets: Decodable {
                struct Point: Decodable {
                    let x: Double?
                    let y: Double?
                }
                let normal: Point?
                let rollover: Point?
            }
            let name: String?
            let accessibilityTitle: String?
            let usagePage: UInt32?
            let usage: UInt32?
            let image: String?
            let imageDown: String?
            let onTop: Bool?
            let anchor: String?
            let align: String?
            let offsets: Offsets?
        }

        let images: Images?
        let inputs: [Input]?
    }
}
