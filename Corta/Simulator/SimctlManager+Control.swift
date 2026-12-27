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
    /// Opens Xcode's interactive simulator host (`DeviceHub.app` on Xcode 27+,
    /// falling back to `Simulator.app` on Xcode 15–26).
    static func interactiveHost() -> URL? {
        let devDir = SimulatorHIDBridge.resolveDeveloperDirectory()
        let devURL = URL(fileURLWithPath: devDir)
        let candidates = [
            devURL.deletingLastPathComponent().appendingPathComponent("Applications/DeviceHub.app").path,
            devURL.appendingPathComponent("Applications/Simulator.app").path,
            "/Applications/Xcode.app/Contents/Applications/DeviceHub.app",
            "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app",
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @MainActor static func openInteractiveWindow(udid: String, host: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        if host.lastPathComponent == "Simulator.app" {
            configuration.arguments = ["-CurrentDeviceUDID", udid]
        }
        _ = try await NSWorkspace.shared.openApplication(at: host, configuration: configuration)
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
            ["devicectl", "device", "orientation", "rotate", "--device", udid, direction.rawValue,
             "--json-output", "-", "--quiet"],
            timeoutSeconds: 10)
        guard output.status == 0 else {
            throw simctlError(
                code: "DEVICECTL_ROTATE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to rotate simulator \(direction.rawValue).")
        }
        await SimulatorPreviewDisplay.shared.invalidate(udid)
        guard DeviceControlJSON.valid(output.stdout) else { return nil }
        return PhysicalOrientation.parse(json: output.stdout)
    }

    static func currentOrientation(udid: String) async -> PhysicalOrientation? {
        guard let output = try? await runXcrun(
            ["devicectl", "device", "orientation", "get", "--device", udid, "--json-output", "-", "--quiet"],
            timeoutSeconds: 5),
            output.status == 0
        else { return nil }
        guard DeviceControlJSON.valid(output.stdout) else { return nil }
        return PhysicalOrientation.parse(json: output.stdout)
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
        let result = try await runSimctl(["reboot", udid], timeoutSeconds: 60)
        guard result.status == 0 else {
            throw simctlError(code: "SIMCTL_REBOOT_FAILED", stderr: result.stderr,
                              fallback: "Failed to restart simulator.")
        }
        try await waitUntilBooted(udid: udid)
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
            ["spawn", udid, "defaults", "write", "com.apple.Accessibility",
                "ReduceMotionEnabled", "-int", enabled ? "1" : "0"],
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
}
