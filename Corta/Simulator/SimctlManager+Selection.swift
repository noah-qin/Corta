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

nonisolated extension SimctlManager {
    /// Resolves a target device from available iOS devices by optional UDID or name.
    static func resolveDevice(
        from devices: [CortaIPCDevice],
        device: String?,
        udid: String?
    ) throws -> CortaIPCDevice {
        if let udid, !udid.isEmpty {
            guard let match = devices.first(where: { $0.udid.simulatorKey == udid.simulatorKey }) else {
                throw CortaIPCError(
                    code: "DEVICE_NOT_FOUND",
                    message: "No available iOS Simulator found with UDID '\(udid)'.")
            }
            return match
        }

        if let device, !device.isEmpty {
            let matches = devices.filter { $0.name.caseInsensitiveCompare(device) == .orderedSame }
            guard !matches.isEmpty else {
                throw CortaIPCError(
                    code: "DEVICE_NOT_FOUND",
                    message: "No available iOS Simulator named '\(device)'. Run 'corta sim list' to see options.")
            }
            if matches.count == 1 { return matches[0] }
            let booted = matches.filter { $0.state == "Booted" }
            if booted.count == 1 { return booted[0] }
            let sorted = matches.sorted { compareRuntimeVersions($0.runtime, $1.runtime) == .orderedDescending }
            if let highest = sorted.first,
                sorted.count > 1,
                compareRuntimeVersions(highest.runtime, sorted[1].runtime) == .orderedDescending
            {
                return highest
            }
            let summary = matches.map { "\($0.name) (\($0.runtime)): \($0.udid)" }.joined(separator: ", ")
            throw CortaIPCError(
                code: "AMBIGUOUS_DEVICE",
                message: "Multiple devices match '\(device)': \(summary). Pass --udid to disambiguate.")
        }

        if let booted = devices.first(where: { $0.state == "Booted" }) {
            return booted
        }
        if let iPhone = devices.first(where: { $0.name.hasPrefix("iPhone") }) {
            return iPhone
        }
        if let first = devices.first {
            return first
        }
        throw CortaIPCError(
            code: "NO_DEVICES",
            message: "No available iOS Simulator devices found. Install an iOS runtime in Xcode.")
    }

    /// Parses `xcrun simctl listapps <udid>` plist output, placing user apps
    /// before system apps and sorting alphabetically by display name.
    static func parseListAppsPlist(_ data: Data) throws -> [SimulatorInstalledApp] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse installed app list from xcrun simctl.")
        }

        var apps: [SimulatorInstalledApp] = []
        apps.reserveCapacity(root.count)
        for (key, value) in root {
            guard let info = value as? [String: Any] else { continue }
            let bundleID = (info["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
            let displayName = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? bundleID
            let version = (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let isSystem = (info["ApplicationType"] as? String)?.caseInsensitiveCompare("System") == .orderedSame
            let path = info["Path"] as? String
            apps.append(SimulatorInstalledApp(
                bundleID: bundleID,
                name: displayName,
                version: version,
                isSystem: isSystem,
                path: path))
        }

        return apps.sorted { lhs, rhs in
            if lhs.isSystem != rhs.isSystem { return !lhs.isSystem }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.bundleID < rhs.bundleID
        }
    }

    /// Parses a `"latitude, longitude"` coordinate pair with strict range checks.
    static func parseCoordinates(_ input: String) -> (latitude: Double, longitude: Double)? {
        let parts = input
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map(String.init)
        guard parts.count == 2,
            let lat = Double(parts[0]),
            let lon = Double(parts[1]),
            lat.isFinite, lon.isFinite,
            (-90.0...90.0).contains(lat),
            (-180.0...180.0).contains(lon)
        else { return nil }
        return (lat, lon)
    }

    /// Reads `CFBundleIdentifier` from a `.app` bundle's `Info.plist`.
    static func readBundleIdentifier(appURL: URL) throws -> String {
        var isDirectory: ObjCBool = false
        guard appURL.pathExtension == "app",
            FileManager.default.fileExists(atPath: appURL.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw CortaIPCError(
                code: "INVALID_APP",
                message: "App bundle does not exist or is not a .app directory: \(appURL.path)")
        }
        let infoPlistURL = appURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoPlistURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let bundleID = plist["CFBundleIdentifier"] as? String,
            !bundleID.isEmpty
        else {
            throw CortaIPCError(
                code: "INVALID_APP",
                message: "Could not read CFBundleIdentifier from \(infoPlistURL.path).")
        }
        return bundleID
    }

    static func formatRuntime(_ runtimeKey: String) -> String {
        let suffix = runtimeKey.hasPrefix(iosRuntimePrefix)
            ? String(runtimeKey.dropFirst(iosRuntimePrefix.count))
            : runtimeKey
        return "iOS " + suffix.replacingOccurrences(of: "-", with: ".")
    }

    static func compareRuntimeVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsParts = lhs.replacingOccurrences(of: "iOS ", with: "").split(separator: ".").compactMap { Int($0) }
        let rhsParts = rhs.replacingOccurrences(of: "iOS ", with: "").split(separator: ".").compactMap { Int($0) }
        let count = max(lhsParts.count, rhsParts.count)
        for index in 0..<count {
            let a = index < lhsParts.count ? lhsParts[index] : 0
            let b = index < rhsParts.count ? rhsParts[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
