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

/// Resolves and caches `SimulatorDeviceChromeProfile` instances from Apple's
/// installed `.simdevicetype` and `DeviceKit/Chrome/*.devicechrome` bundles.
nonisolated enum SimulatorDeviceChrome {
    static let chromeIdentifierPrefix = "com.apple.dt.devicekit.chrome."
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
            androidShell: SimulatorShellAsset.android(directory: meta?.skinPath, panel: panel),
            androidCornerRadiiPixels: cornerRadii)
    }

    private static func readSkinCornerRadiusPixels(skinPath: String?) -> SimulatorCornerRadii? {
        guard let skinPath, skinPath.hasPrefix("/") else { return nil }
        let layoutURL = URL(fileURLWithPath: skinPath, isDirectory: true).appendingPathComponent("layout")
        guard let bytes = try? layoutURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes < 262144,
            let text = try? String(contentsOf: layoutURL, encoding: .utf8),
            let range = text.range(of: #"corner_radius\s+([0-9]+(?:\.[0-9]+)?)"#, options: .regularExpression)
        else { return nil }
        let numberText = text[range].split(whereSeparator: { !$0.isNumber && $0 != "." }).first
        guard let value = numberText.flatMap({ Double($0) }), value > 0 else { return nil }
        return .uniform(CGFloat(value))
    }
}

nonisolated extension SimulatorDeviceChrome {
    /// Pure parser for unit testing and runtime resolution.
    static func parseProfile(
        capabilitiesPlistData: Data?,
        profilePlistData: Data?,
        chromeBundleURL: URL?,
        deviceResourcesURL: URL? = nil
    ) -> SimulatorDeviceChromeProfile? {
        _ = deviceResourcesURL
        let capabilitiesPlist = plist(capabilitiesPlistData)
        let profilePlist = plist(profilePlistData)
        if capabilitiesPlist == nil && profilePlist == nil {
            return nil
        }

        let isTablet = isTablet(profile: profilePlist, capabilities: capabilitiesPlist)

        let defaultLogical = isTablet
            ? SimulatorDeviceChromeProfile.defaultTablet.logicalScreenSize
            : SimulatorDeviceChromeProfile.defaultPhone.logicalScreenSize
        let profileChromeID = (profilePlist?["chromeIdentifier"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        }
        let caps = capabilitiesPlist?["capabilities"] as? [String: Any]
        let fallbackRadius = CGFloat(max(0, (caps?["DeviceCornerRadius"] as? NSNumber)?.doubleValue ?? 0))

        let integratedDisplays = integratedDisplays(in: caps)

        var parsedDisplays: [SimulatorDisplaySpec] = []
        if !integratedDisplays.isEmpty {
            for (index, displayDict) in integratedDisplays.enumerated() {
                parsedDisplays.append(parseDisplay(
                    displayDict, index: index, isTablet: isTablet, fallbackRadius: fallbackRadius,
                    chrome: (profileChromeID, chromeBundleURL)))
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
                    buttons: buttons, shell: .apple(bundle: resolvedChromeURL, logicalSize: defaultLogical)),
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

    private static func plist(_ data: Data?) -> [String: Any]? {
        data.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        }
    }

    private static func isTablet(profile profilePlist: [String: Any]?, capabilities capabilitiesPlist: [String: Any]?)
        -> Bool {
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
    }

    private static func integratedDisplays(in caps: [String: Any]?) -> [[String: Any]] {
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
        return integratedDisplays
    }

    private static func parseDisplay(
        _ displayDict: [String: Any], index: Int, isTablet: Bool, fallbackRadius: CGFloat,
        chrome: (id: String?, url: URL?)
    ) -> SimulatorDisplaySpec {
        let (profileChromeID, chromeBundleURL) = chrome
        let defaultLogical = isTablet
            ? SimulatorDeviceChromeProfile.defaultTablet.logicalScreenSize
            : SimulatorDeviceChromeProfile.defaultPhone.logicalScreenSize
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

        return SimulatorDisplaySpec(
            screenID: screenID,
            pixelSize: pixelSize,
            logicalSize: logicalSize,
            cornerRadii: cornerRadii,
            bezelRatio: bezelRatio,
            buttons: buttons, shell: .apple(bundle: resolvedChromeURL, logicalSize: logicalSize))
    }

    private static func parseCornerRadii(
        displayDict: [String: Any],
        fallbackRadius: CGFloat
    ) -> SimulatorCornerRadii {
        let upperLeft = (displayDict["cornerRadiusUL"] as? NSNumber)?.doubleValue
        let upperRight = (displayDict["cornerRadiusUR"] as? NSNumber)?.doubleValue
        let lowerLeft = (displayDict["cornerRadiusLL"] as? NSNumber)?.doubleValue
        let lowerRight = (displayDict["cornerRadiusLR"] as? NSNumber)?.doubleValue

        if upperLeft != nil || upperRight != nil || lowerLeft != nil || lowerRight != nil {
            let base = upperLeft ?? upperRight ?? lowerLeft ?? lowerRight ?? 0
            return SimulatorCornerRadii(
                topLeading: CGFloat(max(0, upperLeft ?? base)),
                topTrailing: CGFloat(max(0, upperRight ?? base)),
                bottomLeading: CGFloat(max(0, lowerLeft ?? base)),
                bottomTrailing: CGFloat(max(0, lowerRight ?? base)))
        }
        return .uniform(fallbackRadius)
    }
}
