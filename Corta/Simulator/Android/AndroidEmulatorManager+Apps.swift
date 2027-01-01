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
    static func listInstalledApps(udid: String) async throws -> [SimulatorInstalledApp] {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        async let userOut = runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "pm", "list", "packages", "-3"],
            environment: sdk.environment,
            timeoutSeconds: 10)
        async let sysOut = runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "pm", "list", "packages", "-s"],
            environment: sdk.environment,
            timeoutSeconds: 10)

        let userResult = try await userOut
        let sysResult = try await sysOut
        let rows = try installedApps(user: userResult, system: sysResult)
        try await verifyAppTarget(udid: udid, serial: serial)
        return uniqueInstalledApps(rows)
    }

    // The two package queries can disagree during a refresh. Never offer an
    // uninstall action for a package also reported by the system query.
    static func uniqueInstalledApps(_ rows: [SimulatorInstalledApp]) -> [SimulatorInstalledApp] {
        let protected = Set(rows.lazy.filter(\.isSystem).map(\.bundleID))
        var seen = Set<String>()
        return rows.filter { app in
            (app.isSystem || !protected.contains(app.bundleID)) && seen.insert(app.bundleID).inserted
        }
    }

    static func installedApps(user: CommandOutput, system: CommandOutput) throws -> [SimulatorInstalledApp] {
        for result in [user, system] where result.status != 0 {
            throw processError(code: "ADB_LIST_FAILED", stderr: result.stderr,
                               fallback: "Could not load the complete app list.")
        }
        let userApps = parsePackagesOutput(String(decoding: user.stdout, as: UTF8.self), isSystem: false)
        let sysApps = parsePackagesOutput(String(decoding: system.stdout, as: UTF8.self), isSystem: true)
        return userApps + sysApps
    }

    static func installAndLaunch(
        udid: String, apkPath: String, packageName: String?, expectedSerial: String? = nil
    ) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid), expectedSerial == nil || serial == expectedSerial
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let apkURL = URL(fileURLWithPath: apkPath).standardizedFileURL
        guard apkURL.pathExtension.lowercased() == "apk",
            FileManager.default.fileExists(atPath: apkURL.path)
        else {
            throw CortaIPCError(code: "INVALID_APP",
                message: "APK file does not exist or is not an .apk: \(apkURL.path)")
        }

        // The sidebar has just checked its selection. A CLI request has
        // only a cached port, which can now belong to a different AVD.
        if expectedSerial == nil { try await verifyAppTarget(udid: udid, serial: serial) }
        let install = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "install", "-r", apkURL.path],
            environment: sdk.environment,
            timeoutSeconds: 90)
        guard install.status == 0 else {
            throw processError(code: "ADB_INSTALL_FAILED", stderr: install.stderr,
                fallback: "Failed to install \(apkURL.lastPathComponent).")
        }

        var resolvedPackage = packageName.flatMap { $0.isEmpty ? nil : $0 }
        if resolvedPackage == nil, let aapt2 = sdk.aapt2Path,
            let badging = try? await runProcess(
                executable: aapt2,
                arguments: ["dump", "badging", apkURL.path],
                environment: sdk.environment,
                timeoutSeconds: 10),
            badging.status == 0,
            let parsed = parseAAPT2Badging(String(decoding: badging.stdout, as: UTF8.self))
        {
            resolvedPackage = parsed.packageName
        }

        guard let pkg = resolvedPackage else {
            throw CortaIPCError(code: "INSTALLED_PACKAGE_UNKNOWN",
                message: "APK installed. Pass --bundle-id to launch it.")
        }
        try await launchApp(udid: udid, bundleId: pkg, expectedSerial: serial)
        return pkg
    }

    private static func verifyAppTarget(udid: String, serial: String) async throws {
        let name = try await runningAVDName(serial)
        try Task.checkCancellation()
        try validateAppTarget(udid: udid, serial: serial, runningName: name, cached: cachedSerial(for: udid))
    }

    static func validateAppTarget(udid: String, serial: String, runningName: String, cached: String?) throws {
        guard avdName(from: udid) == runningName, cached == serial else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "The selected emulator changed.")
        }
    }

    private static func requireAndroidName(_ name: String) throws {
        guard isValidAndroidName(name) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Not an Android package name: \(name)")
        }
    }

    /// Android may resolve a LAUNCHER activity without a DEFAULT category
    /// yet refuse an implicit package-only start. Accept only a component
    /// belonging to the requested package before sending it back to adb.
    static func launcherComponent(_ output: String, package: String) -> String? {
        guard isValidAndroidName(package),
            let line = output.split(whereSeparator: \.isNewline).last else { return nil }
        let parts = line.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == package, isValidAndroidName(String(parts[1])) else { return nil }
        return "\(package)/\(parts[1])"
    }

    static func launchApp(udid: String, bundleId: String, expectedSerial: String? = nil) async throws {
        try requireAndroidName(bundleId)
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid), expectedSerial == nil || serial == expectedSerial
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let intent = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER"]
        let target = ["-p", "'\(bundleId)'"]
        let shell = ["-s", serial, "shell"]
        let resolution = try await runProcess(
            executable: sdk.adbPath,
            arguments: shell + ["cmd", "package", "resolve-activity", "--brief"] + intent + target,
            environment: sdk.environment, timeoutSeconds: 5)
        let component = resolution.status == 0
            ? launcherComponent(String(decoding: resolution.stdout, as: UTF8.self), package: bundleId) : nil
        let destination = component.map { ["-n", "'\($0)'"] } ?? target
        try Task.checkCancellation()
        try await verifyAppTarget(udid: udid, serial: serial)
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: shell + ["am", "start", "-W"] + intent + destination,
            environment: sdk.environment, timeoutSeconds: 20)
        let report = String(decoding: out.stdout + out.stderr, as: UTF8.self)
        guard out.status == 0, report.contains("Status: ok"), !report.contains("Error:") else {
            throw CortaIPCError(code: "ADB_LAUNCH_FAILED", message: "Android did not confirm launch of \(bundleId).")
        }
        for _ in 0..<6 {
            if try await foreground(udid: udid) == bundleId { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw CortaIPCError(code: "NOT_FOREGROUND", message: "Launch accepted but \(bundleId) is not foreground.")
    }

    static func foreground(udid: String) async throws -> String? {
        guard let sdk = AndroidSDKLocator.locate(), let serial = await resolvedSerial(for: udid) else { return nil }
        let result = try await runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "shell", "dumpsys", "activity", "activities"],
            environment: sdk.environment, timeoutSeconds: 5)
        return foregroundPackage(String(decoding: result.stdout, as: UTF8.self))
    }

    static func foregroundPackage(_ report: String) -> String? {
        for line in report.split(whereSeparator: \.isNewline)
            where line.contains("ResumedActivity") || line.contains("topResumedActivity") {
            for part in line.split(separator: " ") where part.contains("/") {
                let package = String(part.prefix { $0 != "/" })
                if isValidAndroidName(package) { return package }
            }
        }
        return nil
    }

    static func uninstallApp(udid: String, bundleId: String, expectedSerial: String) async throws {
        try requireAndroidName(bundleId)
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = cachedSerial(for: udid), expectedSerial == serial
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "uninstall", bundleId],
            environment: sdk.environment,
            timeoutSeconds: 20)
        guard out.status == 0 else {
            throw processError(code: "ADB_UNINSTALL_FAILED", stderr: out.stderr,
                fallback: "Failed to uninstall \(bundleId).")
        }
    }
}
