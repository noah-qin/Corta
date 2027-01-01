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
        try await shutdownAndWait(udid: udid)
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
        }
    }

    static func bootIfNeeded(udid: String) async throws {
        try await SimulatorBootQueue.shared.perform {
            try await bootAndWait(udid: udid, claimOwnership: true)
        }
    }

    static func shutdownAndWait(udid: String) async throws {
        try await shutdown(udid: udid)
        let deadline = ContinuousClock.now + .seconds(20)
        repeat {
            let state = try await listDevices().first { $0.udid.simulatorKey == udid.simulatorKey }?.state
            if state == "Shutdown" { return }
            try await Task.sleep(for: .milliseconds(300))
        } while ContinuousClock.now < deadline
        throw CortaIPCError(code: "SIMCTL_SHUTDOWN_TIMEOUT", message: "Shutdown did not complete.")
    }

    static func bootAndWait(udid: String, claimOwnership: Bool, retry: Bool = true) async throws {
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
        // Pin the launch before the potentially long bootstatus wait. An
        // IDE can restart the same UDID while this command is suspended.
        let stamp = boot.status == 0 && claimOwnership ? await bootStamp(udid) : nil
        do {
            try await waitUntilBooted(udid: udid)
            try Task.checkCancellation()
            if let stamp { await trackBoot(udid: udid, expected: stamp) }
        } catch let error as CortaIPCError where error.code == "SIMCTL_MIGRATION_FAILED" && retry && boot.status == 0 {
            try await shutdownAndWait(udid: udid)
            try await bootAndWait(udid: udid, claimOwnership: claimOwnership, retry: false)
        }
    }

    static func trackBoot(udid: String, expected: String) async {
        guard let stamp = await bootStamp(udid), stamp == expected, !Task.isCancelled else { return }
        await SimulatorLifecycleTracker.shared.markBootedByCorta(udid: udid) {
            await bootStamp(udid) == stamp
        }
    }

    static func bootStamp(_ udid: String) async -> String? {
        // Scanning disk usage for every simulator can outlive a boot check.
        guard let id = UUID(uuidString: udid),
            let output = try? await runSimctl(["list", "devices", id.uuidString, "-j"], timeoutSeconds: 5),
            output.status == 0 else { return nil }
        return bootStamp(udid, in: output.stdout)
    }

    static func bootStamp(_ udid: String, in data: Data) -> String? {
        struct Listing: Decodable {
            struct Device: Decodable {
                let udid: String
                let state: String
                let isAvailable: Bool?
                let lastBootedAt: String?
                let lastUsedAt: String?
                let dataPath: String?
            }
            let devices: [String: [Device]]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return nil }
        let rows = listing.devices.values.joined().filter { $0.udid.simulatorKey == udid.simulatorKey }
        guard rows.count == 1, let device = rows.first, device.isAvailable != false,
            device.state == "Booted" else { return nil }
        if let stamp = device.lastBootedAt, !stamp.isEmpty { return stamp }
        guard let path = device.dataPath, let used = device.lastUsedAt,
            let date = ISO8601DateFormatter().date(from: used) else { return nil }
        return launchJobStamp(udid: device.udid, dataPath: path, lastUsed: date)
    }

    // Some CoreSimulator versions report lastUsedAt instead of lastBootedAt.
    // A usage date alone cannot establish ownership. Match the live device
    // record to the same launchd job and host boot, or leave the device alone.
    private static func launchJobStamp(udid: String, dataPath: String, lastUsed: Date) -> String? {
        struct Job: Decodable {
            let UDID: UUID
            let state: Int
            let lastUsedAt: Date
            let launchdJobHostBootSessionUUID: UUID
            let launchdJobCoalitionID: UInt64
        }
        guard let id = UUID(uuidString: udid), dataPath.hasPrefix("/"), !dataPath.utf8.contains(0) else { return nil }
        let data = URL(fileURLWithPath: dataPath, isDirectory: true)
        let folder = data.deletingLastPathComponent()
        guard data.lastPathComponent == "data", UUID(uuidString: folder.lastPathComponent) == id,
            let bytes = readDeviceMetadata(folder.appendingPathComponent("device.plist")),
            let job = try? PropertyListDecoder().decode(Job.self, from: bytes),
            job.UDID == id, job.state == 3, job.lastUsedAt == lastUsed,
            job.launchdJobCoalitionID > 0 else { return nil }
        return "job:\(job.launchdJobHostBootSessionUUID):\(job.launchdJobCoalitionID)"
    }

    // CoreSimulator owns this file. Reading it must not change its permissions.
    private static func readDeviceMetadata(_ file: URL) -> Data? {
        let descriptor = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        let limit = 1 << 20
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_size > 0, info.st_size <= limit,
            let bytes = try? handle.read(upToCount: limit + 1), bytes.count == info.st_size else { return nil }
        return bytes
    }

    static func waitUntilBooted(udid: String) async throws {
        let status = try await runSimctl(["bootstatus", udid], timeoutSeconds: 90)
        if bootReportedFailure(status.stdout) || bootReportedFailure(status.stderr) {
            let deadline = ContinuousClock.now + .seconds(30)
            repeat {
                try await Task.sleep(for: .seconds(3))
                if let devices = try? await listDevices(),
                    devices.contains(where: { $0.udid.simulatorKey == udid.simulatorKey && $0.state == "Booted" }),
                    let panel = await SimulatorIntegratedPanel.current(udid: udid), panel.nativeSize != nil {
                    await SimulatorLifecycleTracker.shared.noteMigrationWarning(udid)
                    return
                }
            } while ContinuousClock.now < deadline
            throw CortaIPCError(
                code: "SIMCTL_MIGRATION_FAILED", message: L10n.text("simulator.sidebar.migrationFailed"))
        }
        if status.status != 0 {
            throw simctlError(
                code: "SIMCTL_BOOT_TIMEOUT",
                stderr: status.stderr,
                fallback: "Simulator \(udid) did not finish booting.")
        }
    }

    // Some simctl builds report a terminal migration failure with exit 0.
    static func bootReportedFailure(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return !line.hasPrefix("Monitoring boot status for ")
                && line.range(of: #"\bData Migration Failed\b"#, options: [.regularExpression, .caseInsensitive]) != nil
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
        udid: String, outputPath: String?
    ) async throws -> SimulatorTempStorage.Screenshot {
        let png = try await screenPNG(udid: udid)
        return try SimulatorTempStorage.saveScreenshot(png, outputPath: outputPath)
    }

    static func panelPreview(udid: String) async throws -> (NSImage?, SimulatorIntegratedPanel?) {
        let (displayID, panel) = try await SimulatorPreviewDisplay.shared.resolve(udid)
        let png = try await screenPNG(udid: udid, displayID: displayID, mask: .black)
        _ = try SimulatorTempStorage.dimensions(png)
        return (NSImage(data: png), panel)
    }

    enum ScreenMask: String { case alpha, black, ignored }

    static func screenPNG(udid: String, preview: Bool = false) async throws -> Data {
        let panel = try await SimulatorIntegratedPanel.confirmed(udid: udid)
        return try await screenPNG(udid: udid, displayID: panel.id, mask: preview ? .black : .alpha)
    }

    static func screenPNG(udid: String, displayID: UInt32, mask: ScreenMask) async throws -> Data {
        // Some simctl versions treat "-" as a literal file name despite the help text.
        let url = try SimulatorTempStorage.shared.makeFrameURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let arguments = ["io", udid, "screenshot", "--type=png", "--display=\(displayID)"]
            + ["--mask=" + mask.rawValue, url.path]
        let output = try await runSimctl(arguments, timeoutSeconds: 20)
        guard output.status == 0 else {
            throw simctlError(code: "SIMCTL_SCREENSHOT_FAILED", stderr: output.stderr, fallback: "Screenshot failed.")
        }
        guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 32 * 1024 * 1024 else {
            throw CortaIPCError(code: "INVALID_IMAGE", message: "Oversized iOS screenshot.")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }
}
