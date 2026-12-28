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

nonisolated extension AndroidEmulatorManager {
    // MARK: - Pure unit-testable parsers

    static func parseIniProperties(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";"),
                let equals = trimmed.firstIndex(of: "=")
            else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    static func parseADBDevicesOutput(_ text: String) -> [(serial: String, state: String)] {
        var devices: [(serial: String, state: String)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("List of devices") else { continue }
            let columns = trimmed.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard columns.count >= 2 else { continue }
            let serial = columns[0]
            let state = columns[1]
            if serial.hasPrefix("emulator-") {
                devices.append((serial: serial, state: state))
            }
        }
        return devices
    }

    static func parseAAPT2Badging(_ text: String) -> (packageName: String, launchableActivity: String?)? {
        var packageName: String?
        var launchableActivity: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if packageName == nil, trimmed.hasPrefix("package:") {
                packageName = extractSingleQuotedAttribute("name", from: trimmed)
            } else if launchableActivity == nil, trimmed.hasPrefix("launchable-activity:") {
                launchableActivity = extractSingleQuotedAttribute("name", from: trimmed)
            }
        }
        guard let packageName, !packageName.isEmpty else { return nil }
        return (packageName: packageName, launchableActivity: launchableActivity)
    }

    private static func extractSingleQuotedAttribute(_ key: String, from line: String) -> String? {
        let needle = "\(key)='"
        guard let start = line.range(of: needle) else { return nil }
        let rest = line[start.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    /// `adb shell` joins its arguments into one command line for the device's
    /// shell, so names that go there must be plain Java identifiers.
    static func isValidAndroidName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy {
            (0x30...0x39).contains($0.value) || (0x41...0x5A).contains($0.value)
                || (0x61...0x7A).contains($0.value) || $0 == "." || $0 == "_" || $0 == "$"
        }
    }

    static func parsePackagesOutput(_ text: String, isSystem: Bool) -> [SimulatorInstalledApp] {
        var apps: [SimulatorInstalledApp] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("package:") else { continue }
            let packageID = String(trimmed.dropFirst("package:".count)).trimmingCharacters(in: .whitespaces)
            guard !packageID.isEmpty else { continue }
            let shortName = packageID.split(separator: ".").last.map(String.init) ?? packageID
            apps.append(SimulatorInstalledApp(
                bundleID: packageID,
                name: shortName,
                version: nil,
                isSystem: isSystem,
                path: nil))
        }
        return apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.bundleID < $1.bundleID : order == .orderedAscending
        }
    }

    /// Formats `adb emu geo fix` arguments with **longitude first, latitude second**.
    static func formatGeoFixCommand(latitude: Double, longitude: Double) -> [String] {
        let posix = Locale(identifier: "en_US_POSIX")
        let lon = String(format: "%.6f", locale: posix, longitude)
        let lat = String(format: "%.6f", locale: posix, latitude)
        return ["emu", "geo", "fix", lon, lat]
    }

    static func sanitizeAVDIdentifier(_ name: String) -> String {
        var output = ""
        output.reserveCapacity(name.count)
        for scalar in name.unicodeScalars {
            let isSafe = (0x30...0x39).contains(scalar.value)
                || (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
                || scalar == "." || scalar == "_" || scalar == "-"
            output.append(isSafe ? Character(scalar) : "_")
        }
        while output.hasPrefix("_") { output.removeFirst() }
        while output.hasSuffix("_") { output.removeLast() }
        return output.isEmpty ? "Corta_AVD" : output
    }
}
