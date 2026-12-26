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
    // MARK: - Orientation, inspector, & apps

    static func currentOrientation(udid: String) async -> SimctlManager.PhysicalOrientation? {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid),
            let out = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", serial, "shell", "settings", "get", "system", "user_rotation"],
                environment: sdk.environment,
                timeoutSeconds: 4),
            out.status == 0
        else { return nil }
        let raw = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return switch raw {
        case "0": .portrait
        case "1": .landscapeLeft
        case "2": .portraitUpsideDown
        case "3": .landscapeRight
        default: .portrait
        }
    }

    static func cachedGeometry(for udid: String) -> AndroidDisplayGeometry? {
        displayGeometries.withLock { $0[udid] }
    }

    static func cacheGeometry(_ geometry: AndroidDisplayGeometry?, for udid: String) {
        displayGeometries.withLock { $0[udid] = geometry }
    }

    static func displayGeometry(for udid: String, serial: String) async -> AndroidDisplayGeometry? {
        guard let sdk = AndroidSDKLocator.locate(),
            let out = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", serial, "shell", "dumpsys", "display"],
                environment: sdk.environment,
                timeoutSeconds: 4),
            out.status == 0, !Task.isCancelled else { return nil }
        return AndroidDisplayGeometry.parse(String(decoding: out.stdout, as: UTF8.self), panel: panelSize(for: udid))
    }

    /// On dual-display AVDs the default screencap may return the inactive
    /// panel and write a warning into the PNG stream. Recheck on each capture.
    static func captureDisplayID(udid: String, serial: String) async throws -> UInt64? {
        guard metadata(for: udid)?.hasCoverDisplay == true || cachedGeometry(for: udid)?.displayID != nil
        else { return nil }
        guard let geometry = await displayGeometry(for: udid, serial: serial) else {
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Waiting for the active Android panel.")
        }
        cacheGeometry(geometry, for: udid)
        return geometry.displayID
    }

    /// Pure parser for Android `dumpsys display` `RoundedCorners{[...]}` output.
    static func parseDisplayCornerRadii(from dumpsysOutput: String) -> SimulatorCornerRadii? {
        let blockPattern = #"DisplayDeviceInfo[^\n]*roundedCorners\s+RoundedCorners\{\[([^\]]+)\]\}"#
        let fallbackPattern = #"roundedCorners\s+RoundedCorners\{\[([^\]]+)\]\}"#
        let searchText: Substring
        if let range = dumpsysOutput.range(of: blockPattern, options: .regularExpression) {
            searchText = dumpsysOutput[range]
        } else if let range = dumpsysOutput.range(of: fallbackPattern, options: .regularExpression) {
            searchText = dumpsysOutput[range]
        } else {
            return nil
        }

        let cornerPattern = #"RoundedCorner\{position=(TopLeft|TopRight|BottomLeft|BottomRight),\s*radius=(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: cornerPattern) else { return nil }
        let source = String(searchText)
        let nsRange = NSRange(source.startIndex..., in: source)

        var topLeft: CGFloat = 0
        var topRight: CGFloat = 0
        var bottomLeft: CGFloat = 0
        var bottomRight: CGFloat = 0

        for match in regex.matches(in: source, range: nsRange) {
            guard match.numberOfRanges == 3,
                let posRange = Range(match.range(at: 1), in: source),
                let radRange = Range(match.range(at: 2), in: source),
                let radius = Double(source[radRange])
            else { continue }
            let value = CGFloat(max(0, radius))
            switch source[posRange] {
            case "TopLeft": topLeft = value
            case "TopRight": topRight = value
            case "BottomLeft": bottomLeft = value
            case "BottomRight": bottomRight = value
            default: break
            }
        }

        let radii = SimulatorCornerRadii(
            topLeading: topLeft,
            topTrailing: topRight,
            bottomLeading: bottomLeft,
            bottomTrailing: bottomRight)
        return radii.isZero ? nil : radii
    }

    static func rotate(
        udid: String,
        direction: SimctlManager.RotationDirection
    ) async throws -> SimctlManager.PhysicalOrientation {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let current = await currentOrientation(udid: udid) ?? .portrait
        let next = current.rotated(direction)
        let rotationValue: String = switch next {
        case .portrait: "0"
        case .landscapeLeft: "1"
        case .portraitUpsideDown: "2"
        case .landscapeRight: "3"
        }
        _ = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "put", "system", "accelerometer_rotation", "0"],
            environment: sdk.environment,
            timeoutSeconds: 5)
        let result = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "put", "system", "user_rotation", rotationValue],
            environment: sdk.environment,
            timeoutSeconds: 5)
        guard result.status == 0 else {
            throw processError(code: "ADB_ROTATE_FAILED", stderr: result.stderr,
                fallback: "Failed to rotate Android emulator.")
        }
        return next
    }
}
