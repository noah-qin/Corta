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
    private static let xcrunPath = "/usr/bin/xcrun"
    private static let iosRuntimePrefix = "com.apple.CoreSimulator.SimRuntime.iOS-"
    private static let deviceTypeByUDIDCache = Mutex<[String: String]>([:])
    private static let bundlePathByTypeCache = Mutex<[String: String]>([:])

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

    struct CommandOutput: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    // MARK: - Pure parsing & resolution (unit-testable)

    /// Parses `xcrun simctl list devices available -j` output, keeping only
    /// available iOS runtimes sorted by Booted first, runtime descending, then name.
    static func parseDevicesJSON(_ data: Data) throws -> [CortaIPCDevice] {
        struct Payload: Decodable {
            struct RawDevice: Decodable {
                let udid: String
                let name: String
                let state: String
                let isAvailable: Bool?
                let deviceTypeIdentifier: String?
            }
            let devices: [String: [RawDevice]]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse simulator list from xcrun simctl.")
        }

        var typeMap: [String: String] = [:]
        var result: [CortaIPCDevice] = []
        for (runtimeKey, rawDevices) in payload.devices {
            guard runtimeKey.hasPrefix(iosRuntimePrefix) else { continue }
            let runtime = formatRuntime(runtimeKey)
            for raw in rawDevices where raw.isAvailable ?? true {
                if let typeID = raw.deviceTypeIdentifier, !typeID.isEmpty {
                    typeMap[raw.udid.uppercased()] = typeID
                }
                result.append(CortaIPCDevice(
                    udid: raw.udid,
                    name: raw.name,
                    runtime: runtime,
                    state: raw.state,
                    platform: "ios"))
            }
        }
        if !typeMap.isEmpty {
            deviceTypeByUDIDCache.withLock { cache in
                for (key, value) in typeMap { cache[key] = value }
            }
        }

        return result.sorted { lhs, rhs in
            let lhsBooted = lhs.state == "Booted"
            let rhsBooted = rhs.state == "Booted"
            if lhsBooted != rhsBooted { return lhsBooted }
            let runtimeOrder = compareRuntimeVersions(lhs.runtime, rhs.runtime)
            if runtimeOrder != .orderedSame { return runtimeOrder == .orderedDescending }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.udid < rhs.udid
        }
    }

    /// Parses `xcrun simctl list devicetypes -j`, keeping iPhone and iPad types
    /// and caching their `.simdevicetype` bundle paths for chrome resolution.
    static func parseDeviceTypesJSON(_ data: Data) throws -> [SimulatorDeviceType] {
        struct Payload: Decodable {
            struct RawType: Decodable {
                let identifier: String
                let name: String
                let productFamily: String?
                let bundlePath: String?
            }
            let devicetypes: [RawType]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse device types from xcrun simctl.")
        }

        var pathMap: [String: String] = [:]
        var result: [SimulatorDeviceType] = []
        for raw in payload.devicetypes {
            let family = raw.productFamily ?? ""
            guard family == "iPhone" || family == "iPad" else { continue }
            if let path = raw.bundlePath, !path.isEmpty {
                pathMap[raw.identifier] = path
            }
            result.append(SimulatorDeviceType(
                identifier: raw.identifier,
                name: raw.name,
                productFamily: family,
                bundlePath: raw.bundlePath))
        }
        if !pathMap.isEmpty {
            bundlePathByTypeCache.withLock { cache in
                for (key, value) in pathMap { cache[key] = value }
            }
        }
        return result
    }

    /// Parses `xcrun simctl list runtimes -j`, keeping available iOS runtimes
    /// sorted newest-first and caching supported device type bundle paths.
    static func parseRuntimesJSON(_ data: Data) throws -> [SimulatorRuntime] {
        struct Payload: Decodable {
            struct RawSupportedType: Decodable {
                let identifier: String
                let bundlePath: String?
            }
            struct RawRuntime: Decodable {
                let identifier: String
                let name: String?
                let version: String
                let isAvailable: Bool?
                let supportedDeviceTypes: [RawSupportedType]?
            }
            let runtimes: [RawRuntime]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse runtimes from xcrun simctl.")
        }

        var pathMap: [String: String] = [:]
        var result: [SimulatorRuntime] = []
        for raw in payload.runtimes {
            guard raw.identifier.hasPrefix(iosRuntimePrefix),
                raw.isAvailable ?? false
            else { continue }
            var supportedIDs: Set<String> = []
            for entry in raw.supportedDeviceTypes ?? [] {
                supportedIDs.insert(entry.identifier)
                if let path = entry.bundlePath, !path.isEmpty {
                    pathMap[entry.identifier] = path
                }
            }
            let displayName = raw.name ?? "iOS \(raw.version)"
            result.append(SimulatorRuntime(
                identifier: raw.identifier,
                name: displayName,
                version: raw.version,
                isAvailable: true,
                supportedDeviceTypeIdentifiers: supportedIDs))
        }
        if !pathMap.isEmpty {
            bundlePathByTypeCache.withLock { cache in
                for (key, value) in pathMap { cache[key] = value }
            }
        }
        return result.sorted {
            compareRuntimeVersions($0.version, $1.version) == .orderedDescending
        }
    }

    /// Resolves a target device from available iOS devices by optional UDID or name.
    static func resolveDevice(
        from devices: [CortaIPCDevice],
        device: String?,
        udid: String?
    ) throws -> CortaIPCDevice {
        if let udid, !udid.isEmpty {
            guard let match = devices.first(where: { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }) else {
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

    // MARK: - Live xcrun simctl commands

    static func listDevices() async throws -> [CortaIPCDevice] {
        let output = try await runSimctl(["list", "devices", "available", "-j"], timeoutSeconds: 30)
        guard output.status == 0 else {
            throw simctlError(code: "SIMCTL_LIST_FAILED", stderr: output.stderr, fallback: "simctl list failed.")
        }
        return try parseDevicesJSON(output.stdout)
    }

    static func listDeviceTypes() async throws -> [SimulatorDeviceType] {
        let output = try await runSimctl(["list", "devicetypes", "-j"], timeoutSeconds: 10)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LIST_FAILED",
                stderr: output.stderr,
                fallback: "simctl list devicetypes failed.")
        }
        return try parseDeviceTypesJSON(output.stdout)
    }

    static func listRuntimes() async throws -> [SimulatorRuntime] {
        let output = try await runSimctl(["list", "runtimes", "-j"], timeoutSeconds: 10)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LIST_FAILED",
                stderr: output.stderr,
                fallback: "simctl list runtimes failed.")
        }
        return try parseRuntimesJSON(output.stdout)
    }

    static func createDevice(
        name: String,
        deviceTypeIdentifier: String,
        runtimeIdentifier: String
    ) async throws -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Simulator name cannot be empty.")
        }
        let output = try await runSimctl(
            ["create", trimmedName, deviceTypeIdentifier, runtimeIdentifier],
            timeoutSeconds: 20)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_CREATE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to create simulator '\(trimmedName)'.")
        }
        let udid = String(decoding: output.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !udid.isEmpty else {
            throw CortaIPCError(
                code: "SIMCTL_CREATE_FAILED",
                message: "xcrun simctl create did not return a simulator UDID.")
        }
        return udid
    }

    static func deleteDevice(udid: String) async throws {
        try? await shutdown(udid: udid)
        let output = try await runSimctl(["delete", udid], timeoutSeconds: 20)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_DELETE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to delete simulator \(udid).")
        }
    }

    /// Best-effort synchronous shutdown used during app termination.
    static func shutdownBlocking(udid: String, timeoutSeconds: Double = 2.5) {
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrunPath)
        process.arguments = ["simctl", "shutdown", udid]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        } else {
            process.waitUntilExit()
        }
    }

    static func bootIfNeeded(udid: String) async throws {
        let boot = try await runSimctl(["boot", udid], timeoutSeconds: 30)
        if boot.status != 0 {
            let stderrText = String(decoding: boot.stderr, as: UTF8.self).lowercased()
            if !stderrText.contains("current state: booted") && !stderrText.contains("already booted") {
                throw simctlError(
                    code: "SIMCTL_BOOT_FAILED",
                    stderr: boot.stderr,
                    fallback: "Failed to boot simulator \(udid).")
            }
        }
        let status = try await runSimctl(["bootstatus", udid, "-b"], timeoutSeconds: 90)
        if status.status != 0 {
            throw simctlError(
                code: "SIMCTL_BOOT_TIMEOUT",
                stderr: status.stderr,
                fallback: "Simulator \(udid) did not finish booting.")
        }
    }

    static func installAndLaunch(udid: String, appPath: String, bundleId: String?) async throws -> String {
        let appURL = URL(fileURLWithPath: appPath).standardizedFileURL
        let resolvedBundleId: String
        if let bundleId, !bundleId.isEmpty {
            resolvedBundleId = bundleId
        } else {
            resolvedBundleId = try readBundleIdentifier(appURL: appURL)
        }

        let install = try await runSimctl(["install", udid, appURL.path], timeoutSeconds: 60)
        guard install.status == 0 else {
            throw simctlError(
                code: "SIMCTL_INSTALL_FAILED",
                stderr: install.stderr,
                fallback: "Failed to install \(appURL.lastPathComponent).")
        }

        let launch = try await runSimctl(["launch", udid, resolvedBundleId], timeoutSeconds: 30)
        guard launch.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LAUNCH_FAILED",
                stderr: launch.stderr,
                fallback: "Failed to launch \(resolvedBundleId).")
        }
        return resolvedBundleId
    }

    static func captureScreenshot(
        udid: String,
        outputPath: String?
    ) async throws -> (path: String, width: Int, height: Int) {
        let destinationURL: URL
        if let outputPath, !outputPath.isEmpty {
            destinationURL = try SimulatorTempStorage.validateOutputPath(outputPath)
        } else {
            destinationURL = try SimulatorTempStorage.shared.makeUniqueScreenshotURL()
        }

        let output = try await runSimctl(
            ["io", udid, "screenshot", "--type=png", destinationURL.path],
            timeoutSeconds: 15)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_SCREENSHOT_FAILED",
                stderr: output.stderr,
                fallback: "Failed to capture screenshot.")
        }

        let dimensions = imageDimensions(at: destinationURL)
        return (destinationURL.path, dimensions.width, dimensions.height)
    }

    /// Saves a manual screenshot directly to the user's Desktop with a unique
    /// timestamped filename (never colliding with existing files).
    static func captureScreenshotToDesktop(udid: String) async throws -> String {
        let destinationURL = uniqueDesktopURL(extension: "png")
        let output = try await runSimctl(
            ["io", udid, "screenshot", "--type=png", destinationURL.path],
            timeoutSeconds: 15)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_SCREENSHOT_FAILED",
                stderr: output.stderr,
                fallback: "Failed to save screenshot to Desktop.")
        }
        return destinationURL.path
    }

    /// Starts recording the booted simulator display to a unique `.mp4` file on
    /// the user's Desktop. Call `stop()` on the returned recorder to send `SIGINT`
    /// and finalize the movie cleanly.
    static func startRecordingToDesktop(udid: String) throws -> SimulatorVideoRecorder {
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            throw CortaIPCError(
                code: "XCRUN_MISSING",
                message: "Could not find executable /usr/bin/xcrun. Install Xcode Command Line Tools.")
        }
        let destinationURL = uniqueDesktopURL(extension: "mp4")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrunPath)
        process.arguments = [
            "simctl", "io", udid, "recordVideo", "--codec=h264", "--force", destinationURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_RECORD_FAILED",
                message: "Failed to start screen recording: \(error.localizedDescription)")
        }
        return SimulatorVideoRecorder(process: process, outputURL: destinationURL)
    }

    private static func uniqueDesktopURL(extension ext: String) -> URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = "Corta-Simulator-\(formatter.string(from: Date()))"
        var destinationURL = desktop.appendingPathComponent("\(stem).\(ext)")
        var counter = 1
        while FileManager.default.fileExists(atPath: destinationURL.path) {
            destinationURL = desktop.appendingPathComponent("\(stem)-\(counter).\(ext)")
            counter += 1
        }
        return destinationURL
    }

    /// Opens Xcode's interactive simulator host (`DeviceHub.app` on Xcode 27+,
    /// falling back to `Simulator.app` on Xcode 15–26).
    static func openInteractiveWindow(udid: String) {
        let devDir = SimulatorHIDBridge.resolveDeveloperDirectory()
        let devURL = URL(fileURLWithPath: devDir)
        let candidates = [
            devURL.deletingLastPathComponent().appendingPathComponent("Applications/DeviceHub.app").path,
            devURL.appendingPathComponent("Applications/Simulator.app").path,
            "/Applications/Xcode.app/Contents/Applications/DeviceHub.app",
            "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app",
        ]
        guard let appPath = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if appPath.hasSuffix("Simulator.app") {
            process.arguments = ["-a", appPath, "--args", "-CurrentDeviceUDID", udid]
        } else {
            process.arguments = ["-a", appPath]
        }
        try? process.run()
    }

    /// Captures a preview frame into a single reused file inside Corta's
    /// private `0700` temporary directory (never passes `-`, which `xcrun simctl`
    /// treats as a literal filename in the working directory on this macOS/Xcode).
    static func capturePreviewImage(udid: String) async throws -> NSImage? {
        let previewURL = try SimulatorTempStorage.shared.makePreviewImageURL()
        let output = try await runSimctl(
            ["io", udid, "screenshot", "--type=png", previewURL.path],
            timeoutSeconds: 10)
        guard output.status == 0,
            let data = try? Data(contentsOf: previewURL),
            !data.isEmpty
        else { return nil }
        return NSImage(data: data)
    }

    static func shutdown(udid: String) async throws {
        let output = try await runSimctl(["shutdown", udid], timeoutSeconds: 15)
        if output.status != 0 {
            let stderrText = String(decoding: output.stderr, as: UTF8.self).lowercased()
            if !stderrText.contains("current state: shutdown") {
                throw simctlError(
                    code: "SIMCTL_SHUTDOWN_FAILED",
                    stderr: output.stderr,
                    fallback: "Failed to shut down simulator \(udid).")
            }
        }
    }

    static func rotate(udid: String, direction: RotationDirection) async throws -> PhysicalOrientation? {
        let output = try await runXcrun(
            ["devicectl", "device", "orientation", "rotate", "--device", udid, direction.rawValue],
            timeoutSeconds: 10)
        guard output.status == 0 else {
            throw simctlError(
                code: "DEVICECTL_ROTATE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to rotate simulator \(direction.rawValue).")
        }
        let stdoutText = String(decoding: output.stdout, as: UTF8.self)
        return PhysicalOrientation.parse(devicectlOutput: stdoutText)
    }

    static func currentOrientation(udid: String) async -> PhysicalOrientation? {
        guard let output = try? await runXcrun(
            ["devicectl", "device", "orientation", "get", "--device", udid],
            timeoutSeconds: 5),
            output.status == 0
        else { return nil }
        let stdoutText = String(decoding: output.stdout, as: UTF8.self)
        return PhysicalOrientation.parse(devicectlOutput: stdoutText)
    }

    static func toggleAppearance(udid: String) async throws -> String {
        let currentOutput = try await runSimctl(["ui", udid, "appearance"], timeoutSeconds: 5)
        let current = String(decoding: currentOutput.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let next = current == "dark" ? "light" : "dark"
        let setOutput = try await runSimctl(["ui", udid, "appearance", next], timeoutSeconds: 5)
        guard setOutput.status == 0 else {
            throw simctlError(
                code: "SIMCTL_APPEARANCE_FAILED",
                stderr: setOutput.stderr,
                fallback: "Failed to toggle simulator appearance.")
        }
        return next
    }

    static func restart(udid: String) async throws {
        try? await shutdown(udid: udid)
        try await bootIfNeeded(udid: udid)
    }

    static func erase(udid: String) async throws {
        try? await shutdown(udid: udid)
        let output = try await runSimctl(["erase", udid], timeoutSeconds: 30)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_ERASE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to erase simulator \(udid).")
        }
    }

    static func fetchInspectorState(udid: String) async -> SimulatorInspectorState {
        async let appearanceOut = try? runSimctl(["ui", udid, "appearance"], timeoutSeconds: 5)
        async let contentSizeOut = try? runSimctl(["ui", udid, "content_size"], timeoutSeconds: 5)
        async let contrastOut = try? runSimctl(["ui", udid, "increase_contrast"], timeoutSeconds: 5)
        async let reduceMotionOut = try? runSimctl(
            ["spawn", udid, "defaults", "read", "com.apple.Accessibility", "ReduceMotionEnabled"],
            timeoutSeconds: 5)

        var state = SimulatorInspectorState()
        if let out = await appearanceOut, out.status == 0 {
            let value = String(decoding: out.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let parsed = SimulatorAppearance(rawValue: value) {
                state.appearance = parsed
            }
        }
        if let out = await contentSizeOut, out.status == 0 {
            let value = String(decoding: out.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let parsed = SimulatorContentSize(rawValue: value) {
                state.contentSize = parsed
            }
        }
        if let out = await contrastOut, out.status == 0 {
            let value = String(decoding: out.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            state.increaseContrast = (value == "enabled")
        }
        if let out = await reduceMotionOut, out.status == 0 {
            let value = String(decoding: out.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            state.reduceMotion = (value == "1" || value == "true" || value == "yes")
        }
        return state
    }

    static func setAppearance(udid: String, appearance: SimulatorAppearance) async throws {
        let output = try await runSimctl(["ui", udid, "appearance", appearance.rawValue], timeoutSeconds: 5)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_APPEARANCE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to set simulator appearance.")
        }
    }

    static func setContentSize(udid: String, size: SimulatorContentSize) async throws {
        let output = try await runSimctl(["ui", udid, "content_size", size.rawValue], timeoutSeconds: 5)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_UI_FAILED",
                stderr: output.stderr,
                fallback: "Failed to set simulator text size.")
        }
    }

    static func setIncreaseContrast(udid: String, enabled: Bool) async throws {
        let output = try await runSimctl(
            ["ui", udid, "increase_contrast", enabled ? "enabled" : "disabled"],
            timeoutSeconds: 5)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_UI_FAILED",
                stderr: output.stderr,
                fallback: "Failed to update Increase Contrast.")
        }
    }

    static func setReduceMotion(udid: String, enabled: Bool) async throws {
        let output = try await runSimctl(
            ["spawn", udid, "defaults", "write", "com.apple.Accessibility", "ReduceMotionEnabled", "-int", enabled ? "1" : "0"],
            timeoutSeconds: 8)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_UI_FAILED",
                stderr: output.stderr,
                fallback: "Failed to update Reduce Motion.")
        }
        SimulatorHIDBridge.shared.postDarwinNotification(
            udid: udid,
            name: "com.apple.accessibility.reduce.motion.status")
    }

    static func setLocation(udid: String, latitude: Double, longitude: Double) async throws {
        let formatted = String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
        let output = try await runSimctl(["location", udid, "set", formatted], timeoutSeconds: 8)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LOCATION_FAILED",
                stderr: output.stderr,
                fallback: "Failed to set simulated location.")
        }
    }

    static func clearLocation(udid: String) async throws {
        let output = try await runSimctl(["location", udid, "clear"], timeoutSeconds: 8)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LOCATION_FAILED",
                stderr: output.stderr,
                fallback: "Failed to clear simulated location.")
        }
    }

    static func listInstalledApps(udid: String) async throws -> [SimulatorInstalledApp] {
        let output = try await runSimctl(["listapps", udid], timeoutSeconds: 15)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LISTAPPS_FAILED",
                stderr: output.stderr,
                fallback: "Failed to list installed apps.")
        }
        return try parseListAppsPlist(output.stdout)
    }

    static func launchApp(udid: String, bundleId: String) async throws {
        let output = try await runSimctl(["launch", udid, bundleId], timeoutSeconds: 20)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_LAUNCH_FAILED",
                stderr: output.stderr,
                fallback: "Failed to launch \(bundleId).")
        }
    }

    static func uninstallApp(udid: String, bundleId: String) async throws {
        let output = try await runSimctl(["uninstall", udid, bundleId], timeoutSeconds: 20)
        guard output.status == 0 else {
            throw simctlError(
                code: "SIMCTL_UNINSTALL_FAILED",
                stderr: output.stderr,
                fallback: "Failed to uninstall \(bundleId).")
        }
    }

    // MARK: - Subprocess runner

    static func runSimctl(_ arguments: [String], timeoutSeconds: Double) async throws -> CommandOutput {
        try await runXcrun(["simctl"] + arguments, timeoutSeconds: timeoutSeconds)
    }

    private static func runXcrun(_ arguments: [String], timeoutSeconds: Double) async throws -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            throw CortaIPCError(
                code: "XCRUN_MISSING",
                message: "Could not find executable /usr/bin/xcrun. Install Xcode Command Line Tools.")
        }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: xcrunPath)
            process.arguments = arguments
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let group = DispatchGroup()
            let outputBuffer = Mutex<(stdout: Data, stderr: Data)>((Data(), Data()))

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                outputBuffer.withLock { $0.stdout = data }
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                outputBuffer.withLock { $0.stderr = data }
                group.leave()
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.closeFile()
                stderrPipe.fileHandleForReading.closeFile()
                throw CortaIPCError(
                    code: "SIMCTL_EXEC_FAILED",
                    message: "Failed to launch xcrun simctl: \(error.localizedDescription)")
            }

            let clock = SuspendingClock()
            let deadline = clock.now + .milliseconds(Int64(timeoutSeconds * 1000))
            while process.isRunning && clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                let killDeadline = clock.now + .seconds(2)
                while process.isRunning && clock.now < killDeadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                stdoutPipe.fileHandleForReading.closeFile()
                stderrPipe.fileHandleForReading.closeFile()
                throw CortaIPCError(
                    code: "SIMCTL_TIMEOUT",
                    message: "xcrun timed out after \(Int(timeoutSeconds))s.")
            }

            process.waitUntilExit()
            let drainState = Mutex(false)
            let drained = await withCheckedContinuation { continuation in
                group.notify(queue: .global(qos: .userInitiated)) {
                    let shouldResume = drainState.withLock { resumed -> Bool in
                        if resumed { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { continuation.resume(returning: true) }
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) {
                    let shouldResume = drainState.withLock { resumed -> Bool in
                        if resumed { return false }
                        resumed = true
                        return true
                    }
                    if shouldResume { continuation.resume(returning: false) }
                }
            }
            if !drained {
                stdoutPipe.fileHandleForReading.closeFile()
                stderrPipe.fileHandleForReading.closeFile()
            }
            let captured = outputBuffer.withLock { $0 }
            return CommandOutput(status: process.terminationStatus, stdout: captured.stdout, stderr: captured.stderr)
        }.value
    }

    private static func imageDimensions(at url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (width, height)
    }

    private static func simctlError(code: String, stderr: Data, fallback: String) -> CortaIPCError {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.isEmpty ? fallback : String(text.prefix(500))
        return CortaIPCError(code: code, message: message)
    }
}

/// Manages an active `xcrun simctl io recordVideo` subprocess and cleanly
/// finalizes the `.mp4` on `SIGINT`.
nonisolated final class SimulatorVideoRecorder: @unchecked Sendable {
    let outputURL: URL
    private let process: Process
    private let stopLock = NSLock()
    private var didSignalStop = false

    init(process: Process, outputURL: URL) {
        self.process = process
        self.outputURL = outputURL
    }

    func stop() async -> URL {
        let shouldSignal = stopLock.withLock { () -> Bool in
            guard !didSignalStop else { return false }
            didSignalStop = true
            return true
        }
        let process = self.process
        let url = self.outputURL
        await Task.detached(priority: .userInitiated) {
            if shouldSignal, process.isRunning {
                kill(process.processIdentifier, SIGINT)
            }
            let clock = SuspendingClock()
            let deadline = clock.now + .seconds(6)
            while process.isRunning && clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                process.terminate()
                let killDeadline = clock.now + .seconds(1)
                while process.isRunning && clock.now < killDeadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
            if !process.isRunning {
                process.waitUntilExit()
            }
        }.value
        return url
    }
}
