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
import CortaIPC
import Foundation
import ImageIO
import Synchronization

nonisolated struct SimulatorDeviceType: Sendable, Hashable, Identifiable {
    let identifier: String
    let name: String
    let productFamily: String
    let bundlePath: String?

    var id: String { identifier }
}

nonisolated struct SimulatorRuntime: Sendable, Hashable, Identifiable {
    let identifier: String
    let name: String
    let version: String
    let isAvailable: Bool
    let supportedDeviceTypeIdentifiers: Set<String>

    var id: String { identifier }
}

nonisolated enum SimulatorAppearance: String, Sendable, CaseIterable {
    case light
    case dark
}

nonisolated enum SimulatorContentSize: String, Sendable, CaseIterable, Identifiable {
    case extraSmall = "extra-small"
    case small = "small"
    case medium = "medium"
    case large = "large"
    case extraLarge = "extra-large"
    case extraExtraLarge = "extra-extra-large"
    case extraExtraExtraLarge = "extra-extra-extra-large"
    case accessibilityMedium = "accessibility-medium"
    case accessibilityLarge = "accessibility-large"
    case accessibilityExtraLarge = "accessibility-extra-large"
    case accessibilityExtraExtraLarge = "accessibility-extra-extra-large"
    case accessibilityExtraExtraExtraLarge = "accessibility-extra-extra-extra-large"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .extraSmall: "XS"
        case .small: "S"
        case .medium: "M"
        case .large: "L"
        case .extraLarge: "XL"
        case .extraExtraLarge: "XXL"
        case .extraExtraExtraLarge: "XXXL"
        case .accessibilityMedium: "AX1"
        case .accessibilityLarge: "AX2"
        case .accessibilityExtraLarge: "AX3"
        case .accessibilityExtraExtraLarge: "AX4"
        case .accessibilityExtraExtraExtraLarge: "AX5"
        }
    }
}

nonisolated struct SimulatorInspectorState: Sendable, Equatable {
    var appearance: SimulatorAppearance = .light
    var contentSize: SimulatorContentSize = .large
    var increaseContrast: Bool = false
    var reduceMotion: Bool = false
}

nonisolated struct SimulatorLocationPreset: Sendable, Hashable, Identifiable {
    let id: String
    let displayName: String
    let latitude: Double
    let longitude: Double

    static let presets: [SimulatorLocationPreset] = [
        SimulatorLocationPreset(
            id: "apple-park",
            displayName: "Apple Park",
            latitude: 37.3346,
            longitude: -122.0090),
        SimulatorLocationPreset(
            id: "san-francisco",
            displayName: "San Francisco",
            latitude: 37.7749,
            longitude: -122.4194),
        SimulatorLocationPreset(
            id: "new-york",
            displayName: "New York",
            latitude: 40.7128,
            longitude: -74.0060),
        SimulatorLocationPreset(
            id: "tokyo",
            displayName: "Tokyo",
            latitude: 35.6762,
            longitude: 139.6503),
        SimulatorLocationPreset(
            id: "london",
            displayName: "London",
            latitude: 51.5074,
            longitude: -0.1278),
        SimulatorLocationPreset(
            id: "shanghai",
            displayName: "Shanghai",
            latitude: 31.2304,
            longitude: 121.4737),
        SimulatorLocationPreset(
            id: "beijing",
            displayName: "Beijing",
            latitude: 39.9042,
            longitude: 116.4074),
    ]
}

nonisolated struct SimulatorInstalledApp: Sendable, Hashable, Identifiable {
    let bundleID: String
    let name: String
    let version: String?
    let isSystem: Bool
    let path: String?

    var id: String { bundleID }
}

/// Executes `xcrun simctl` commands off the main thread with bounded timeouts
/// and strict argument arrays (never invoking a shell).
nonisolated enum SimctlManager {
    static let xcrunPath = "/usr/bin/xcrun"
    static let iosRuntimePrefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
    static let deviceTypeByUDIDCache = Mutex<[String: String]>([:])
    static let bundlePathByTypeCache = Mutex<[String: String]>([:])

    static func deviceTypeIdentifier(for udid: String) -> String? {
        deviceTypeByUDIDCache.withLock { $0[udid.uppercased()] }
    }

    static func bundlePath(forDeviceTypeIdentifier identifier: String) -> String? {
        bundlePathByTypeCache.withLock { $0[identifier] }
    }

    enum RotationDirection: String, Sendable {
        case left
        case right
    }

    enum PhysicalOrientation: UInt32, Sendable {
        case portrait = 1
        case portraitUpsideDown = 2
        case landscapeRight = 3  // 90° clockwise from portrait
        case landscapeLeft = 4   // 90° counter-clockwise from portrait

        var isLandscape: Bool {
            self == .landscapeRight || self == .landscapeLeft
        }

        func rotated(_ direction: RotationDirection) -> PhysicalOrientation {
            switch direction {
            case .right:
                switch self {
                case .portrait: .landscapeRight
                case .landscapeRight: .portraitUpsideDown
                case .portraitUpsideDown: .landscapeLeft
                case .landscapeLeft: .portrait
                }
            case .left:
                switch self {
                case .portrait: .landscapeLeft
                case .landscapeLeft: .portraitUpsideDown
                case .portraitUpsideDown: .landscapeRight
                case .landscapeRight: .portrait
                }
            }
        }

        static func parse(devicectlOutput: String) -> PhysicalOrientation? {
            let prefixes = [
                "New Device Orientation:",
                "Current Device Non-flat Orientation:",
                "Current Device Orientation:",
            ]
            for prefix in prefixes {
                for line in devicectlOutput.split(whereSeparator: \.isNewline) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix(prefix) else { continue }
                    let value = trimmed.dropFirst(prefix.count)
                        .trimmingCharacters(in: .whitespaces)
                        .lowercased()
                        .filter { $0 != " " && $0 != "_" && $0 != "-" }
                    switch value {
                    case "portrait": return .portrait
                    case "portraitupsidedown": return .portraitUpsideDown
                    case "landscaperight": return .landscapeRight
                    case "landscapeleft": return .landscapeLeft
                    default: continue
                    }
                }
            }
            return nil
        }
    }

    typealias CommandOutput = SimulatorCommand.Output

    // MARK: - Pure parsing & resolution (unit-testable)
}
