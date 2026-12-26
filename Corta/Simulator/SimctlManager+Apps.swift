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

    static func runXcrun(_ arguments: [String], timeoutSeconds: Double) async throws -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
            throw CortaIPCError(
                code: "XCRUN_MISSING",
                message: "Could not find executable /usr/bin/xcrun. Install Xcode Command Line Tools.")
        }
        return try await SimulatorCommand.run(
            xcrunPath, arguments, timeout: timeoutSeconds, timeoutCode: "SIMCTL_TIMEOUT")
    }

    static func simctlError(code: String, stderr: Data, fallback: String) -> CortaIPCError {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let message = text.isEmpty ? fallback : String(text.prefix(500))
        return CortaIPCError(code: code, message: message)
    }
}
