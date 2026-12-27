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

import AppKit
import CoreGraphics
import CortaIPC
import Darwin
import Foundation
import ImageIO
import os
import Synchronization

/// Metadata parsed from an AVD's `.ini` and `.avd/config.ini` files.
nonisolated struct AndroidAVDMetadata: Sendable, Equatable {
    let avdName: String
    let displayName: String
    let apiLevel: String
    let avdDirectoryURL: URL
    let iniURL: URL
    let lcdWidth: Int
    let lcdHeight: Int
    let lcdDensity: Int
    var skinName: String?
    var skinPath: String?
    var deviceName: String?
    var abi: String?
    var hasCoverDisplay = false
    var hasHinge = false
    var modeSizes: [AndroidEmulatorMessages.Mode: CGSize] = [:]

    /// Read declared panel sizes only. ImageFormat selects the current mode.
    static func resizableSizes(_ value: String?) -> [AndroidEmulatorMessages.Mode: CGSize] {
        var sizes: [AndroidEmulatorMessages.Mode: CGSize] = [:]
        for item in value?.split(separator: ",") ?? [] {
            let parts = item.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 5, !parts[0].isEmpty, let id = UInt64(parts[1]),
                let mode = AndroidEmulatorMessages.Mode(rawValue: id),
                let width = Int(parts[2]), (1...8192).contains(width),
                let height = Int(parts[3]), (1...8192).contains(height) else { continue }
            sizes[mode] = CGSize(width: width, height: height)
        }
        return sizes
    }

    var isTablet: Bool {
        let smallestWidthDp = (min(lcdWidth, lcdHeight) * 160) / max(1, lcdDensity)
        return smallestWidthDp >= 600
    }
}

/// Hardware profile preset for creating new Android Virtual Devices without
/// requiring `avdmanager` or Java.
nonisolated struct AndroidDevicePreset: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let lcdWidth: Int
    let lcdHeight: Int
    let lcdDensity: Int
    let ramMB: Int
    let isTablet: Bool

    static let presets: [AndroidDevicePreset] = [
        AndroidDevicePreset(
            id: "medium_phone",
            name: "Medium Phone",
            lcdWidth: 1080,
            lcdHeight: 2400,
            lcdDensity: 420,
            ramMB: 2048,
            isTablet: false),
        AndroidDevicePreset(
            id: "compact_phone",
            name: "Compact Phone",
            lcdWidth: 1080,
            lcdHeight: 2280,
            lcdDensity: 420,
            ramMB: 2048,
            isTablet: false),
        AndroidDevicePreset(
            id: "large_phone",
            name: "Large Phone",
            lcdWidth: 1344,
            lcdHeight: 2992,
            lcdDensity: 480,
            ramMB: 3072,
            isTablet: false),
        AndroidDevicePreset(
            id: "medium_tablet",
            name: "Medium Tablet",
            lcdWidth: 2560,
            lcdHeight: 1600,
            lcdDensity: 320,
            ramMB: 3072,
            isTablet: true),
    ]
}

/// Zero-dependency Android Emulator backend driven directly by `adb`,
/// `emulator`, and `aapt2` with strict argument arrays and zero residue.
nonisolated enum AndroidEmulatorManager {
    static let udidPrefix = "android:"
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-emulator")
    static let serialByAVDCache = Mutex<[String: String]>([:])
    static let metadataByAVDCache = Mutex<[String: AndroidAVDMetadata]>([:])
    static let screenSizeBySerialCache = Mutex<[String: CGSize]>([:])
    static let displayGeometries = Mutex<[String: AndroidDisplayGeometry]>([:])

    static let contentSizeFontScales: [SimulatorContentSize: Double] = [
        .extraSmall: 0.85,
        .small: 0.90,
        .medium: 0.95,
        .large: 1.00,
        .extraLarge: 1.10,
        .extraExtraLarge: 1.15,
        .extraExtraExtraLarge: 1.25,
        .accessibilityMedium: 1.35,
        .accessibilityLarge: 1.50,
        .accessibilityExtraLarge: 1.65,
        .accessibilityExtraExtraLarge: 1.80,
        .accessibilityExtraExtraExtraLarge: 2.00,
    ]

    static func makeUDID(avdName: String) -> String {
        "\(udidPrefix)\(avdName)"
    }

    static func avdName(from udid: String) -> String? {
        guard udid.hasPrefix(udidPrefix) else { return nil }
        let name = String(udid.dropFirst(udidPrefix.count))
        // The name becomes a path under the AVD root, so it must stay one
        // component of it.
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return name
    }

    static func isAndroidUDID(_ udid: String) -> Bool {
        udid.hasPrefix(udidPrefix)
    }

    static func metadata(for udid: String) -> AndroidAVDMetadata? {
        guard let name = avdName(from: udid) else { return nil }
        return metadataByAVDCache.withLock { $0[name] }
    }

    static func avdDirectoryURL(for udid: String) -> URL? {
        guard let name = avdName(from: udid) else { return nil }
        if let cached = metadataByAVDCache.withLock({ $0[name]?.avdDirectoryURL }) {
            return cached
        }
        guard let sdk = AndroidSDKLocator.locate() else { return nil }
        let iniURL = sdk.avdRootDirectory.appendingPathComponent("\(name).ini")
        if let text = try? String(contentsOf: iniURL, encoding: .utf8) {
            let props = parseIniProperties(text)
            if let path = props["path"], !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return sdk.avdRootDirectory.appendingPathComponent("\(name).avd", isDirectory: true)
    }

    static func cachedSerial(for udid: String) -> String? {
        guard let name = avdName(from: udid) else { return nil }
        return serialByAVDCache.withLock { $0[name] }
    }
}
