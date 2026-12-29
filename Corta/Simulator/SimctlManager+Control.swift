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

    @MainActor static func runningInteractiveHost(at host: URL) -> NSRunningApplication? {
        guard let identifier = Bundle(url: host)?.bundleIdentifier else { return nil }
        let expected = host.resolvingSymlinksInPath().standardizedFileURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == expected
        }
    }

    @discardableResult @MainActor
    static func openInteractiveWindow(
        udid: String, host: URL, activate: Bool = true
    ) async throws -> NSRunningApplication {
        guard let bundle = Bundle(url: host), let executable = bundle.executableURL,
            FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: host.path])
        }
        if let running = runningInteractiveHost(at: host) {
            guard !activate || running.activate(options: [.activateAllWindows]) else {
                throw CortaIPCError(code: "HOST_ACTIVATION_FAILED", message: "Could not activate \(host.path).")
            }
            return running
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        if host.lastPathComponent == "Simulator.app" {
            configuration.arguments = ["-CurrentDeviceUDID", udid]
        }
        return try await NSWorkspace.shared.openApplication(at: host, configuration: configuration)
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

    /// A successful relative devicectl rotation can be overwritten on the
    /// next motion sample on Duo. Move the actual picker, then read back
    /// the same panel. The native DeviceKit toolbar owns its own controls.
    private static func rotateDuo(
        udid: String, panel: SimulatorIntegratedPanel, direction: RotationDirection
    ) async throws -> PhysicalOrientation {
        guard let pose = panel.chassisOrientation, !panel.rotationLocked else {
            throw CortaIPCError(code: "ROTATION_UNAVAILABLE", message: "The device pose is locked or unknown.")
        }
        let requested = pose.rotated(direction)
        try SimulatorDTUHIDClient.shared.setChassis(requested, udid: udid)
        await SimulatorPreviewDisplay.shared.invalidate(udid)
        for delay in [120, 240] {
            try await Task.sleep(for: .milliseconds(delay))
            guard let current = await SimulatorIntegratedPanel.current(udid: udid) else { continue }
            guard current.id == panel.id else { break }
            if current.chassisOrientation == requested { return requested }
        }
        try Task.checkCancellation()
        throw CortaIPCError(code: "ROTATION_UNVERIFIED", message: "The simulator did not retain the requested pose.")
    }

    static func rotate(udid: String, direction: RotationDirection) async throws -> PhysicalOrientation? {
        if SimulatorDTUHIDClient.isRequired, let panel = await SimulatorIntegratedPanel.current(udid: udid),
           panel.hingeAction != nil {
            return try await rotateDuo(udid: udid, panel: panel, direction: direction)
        }
        return try await changeOrientation(udid: udid, operation: "rotate", value: direction.rawValue)
    }

    /// A verified single screen has no hinge to resolve. Absolute requests
    /// also let several taps during one command converge in one more command.
    static func setSingleScreenPose(udid: String, pose: PhysicalOrientation) async throws -> PhysicalOrientation {
        let value: String = switch pose {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        case .landscapeLeft: "landscapeLeft"
        case .landscapeRight: "landscapeRight"
        }
        if let result = try await changeOrientation(udid: udid, operation: "set", value: value) {
            return result
        }
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: udid)
        guard let actual = panel.chassisOrientation else {
            throw CortaIPCError(code: "ROTATION_UNVERIFIED", message: "Could not confirm simulator orientation.")
        }
        return actual
    }

    private static func changeOrientation(
        udid: String, operation: String, value: String
    ) async throws -> PhysicalOrientation? {
        try Task.checkCancellation()
        let output = try await runXcrun(
            ["devicectl", "device", "orientation", operation, "--device", udid, value,
             "--json-output", "-", "--quiet"],
            timeoutSeconds: 10)
        guard output.status == 0 else {
            throw simctlError(
                code: "DEVICECTL_ROTATE_FAILED",
                stderr: output.stderr,
                fallback: "Failed to rotate simulator (\(value)).")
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

    enum RestartRoute: String, Sendable {
        case reboot, legacy, recovery
    }

    @discardableResult
    static func restart(udid: String) async throws -> RestartRoute {
        try await SimulatorBootQueue.shared.perform {
            let owned = await SimulatorLifecycleTracker.shared.verifiedBoot(udid) != nil
            let restart = try await runSimctl(["reboot", udid], timeoutSeconds: 60)
            if restart.status != 0 {
                guard rebootUnavailable(restart.stderr) else {
                    throw simctlError(code: "SIMCTL_REBOOT_FAILED", stderr: restart.stderr,
                                      fallback: "Failed to restart simulator \(udid).")
                }
                try await shutdownAndWait(udid: udid)
                try await bootAndWait(udid: udid, claimOwnership: owned)
                return .legacy
            }
            let stamp = owned ? await bootStamp(udid) : nil
            do {
                // Do not pass -b. The reboot command already owns the boot.
                try await waitUntilBooted(udid: udid)
                if let stamp { await trackBoot(udid: udid, expected: stamp) }
                return .reboot
            } catch let error as CortaIPCError where error.code == "SIMCTL_MIGRATION_FAILED" {
                // Only retry after the health check has failed for 30s.
                try await shutdownAndWait(udid: udid)
                try await bootAndWait(udid: udid, claimOwnership: owned, retry: false)
                return .recovery
            }
        }
    }

    static func rebootUnavailable(_ error: Data) -> Bool {
        let text = String(decoding: error, as: UTF8.self).lowercased()
        return text.split(whereSeparator: \.isNewline).contains { line in
            (line.hasPrefix("unrecognized subcommand") || line.hasPrefix("unknown subcommand")
                || line.hasPrefix("invalid subcommand")) && line.contains("reboot")
        }
    }

    static func erase(udid: String) async throws {
        try await shutdownAndWait(udid: udid)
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
            if value == "enabled" || value == "disabled" { state.increaseContrast = value == "enabled" }
        }
        if let out = await reduceMotionOut, out.status == 0 {
            let value = String(decoding: out.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            switch value {
            case "1", "true", "yes": state.reduceMotion = true
            case "0", "false", "no": state.reduceMotion = false
            default: break
            }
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
