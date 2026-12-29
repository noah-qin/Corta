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

/// Applied only to a new emulator process. Existing devices keep their launch settings.
nonisolated enum AndroidPerformance: String, CaseIterable, Sendable {
    case standard
    case compact
    case powerSaver = "power-saver"

    var arguments: [String] {
        guard self != .standard else { return [] }
        // The Play Store API 37 image raises -memory alone to 4096.
        // A snapshot from the regular profile can also restore the old RAM.
        let compact = ["-lowram", "-memory", "2048", "-no-snapshot-load"]
        return self == .powerSaver ? compact + ["-cores", "2", "-vsync-rate", "30"] : compact
    }
}

nonisolated extension AndroidEmulatorManager {
    @discardableResult
    static func bootIfNeeded(udid: String) async throws -> String {
        try await SimulatorBootQueue.shared.perform { try await startAVD(udid: udid) }
    }

    private static func startAVD(udid: String) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK (adb/emulator) was not found.")
        }
        guard let targetName = avdName(from: udid) else {
            throw CortaIPCError(code: "INVALID_DEVICE", message: "Invalid Android AVD identifier: \(udid)")
        }

        if let existing = await resolvedSerial(for: udid) {
            // A serial may be online before the Android framework is ready.
            // Never start a second copy of an externally booting device.
            let deadline = ContinuousClock.now + .seconds(90)
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if await isBootCompleted(sdk: sdk, serial: existing) { return existing }
                try await Task.sleep(for: .milliseconds(600))
            }
            throw CortaIPCError(code: "ANDROID_BOOT_TIMEOUT", message: "Android did not finish booting.")
        }

        if let abi = metadata(for: udid)?.abi ?? abi(forAVD: targetName, sdk: sdk),
            !isHardwareAcceleratedABI(abi)
        {
            throw CortaIPCError(
                code: "ANDROID_IMAGE_UNSUPPORTED",
                message:
                    "Android emulator '\(targetName)' uses \(abi)."
                        + " Select a \(preferredABI) system image for hardware acceleration.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: sdk.emulatorPath)
        let profile = await MainActor.run { ConfigurationStore.shared.configuration.androidPerformance }
        let metadata = metadata(for: udid)
        process.arguments = launchArguments(avdName: targetName, profile: profile,
            resizable: metadata?.deviceName == "resizable" || (metadata?.modeSizes.count ?? 0) > 1)
        process.environment = sdk.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw CortaIPCError(
                code: "ANDROID_BOOT_FAILED",
                message: "Failed to launch Android emulator '\(targetName)': \(error.localizedDescription)")
        }

        defer {
            if Task.isCancelled && process.isRunning { process.terminate() }
        }
        let serial = try await waitForBoot(process, udid: udid, sdk: sdk, targetName: targetName)
        try Task.checkCancellation()
        await trackLaunch(process, name: targetName, serial: serial)
        return serial
    }

    private static func trackLaunch(_ process: Process, name: String, serial: String) async {
        guard process.isRunning else { return }
        let launch = SimulatorLifecycleTracker.AndroidLaunch(process: process, serial: serial)
        await SimulatorLifecycleTracker.shared.markBootedByCorta(udid: makeUDID(avdName: name), android: launch) {
            launch.matches(serial) && serialByAVDCache.withLock { $0[name] == serial }
        }
    }

    private static func waitForBoot(
        _ process: Process, udid: String, sdk: AndroidSDKPaths, targetName: String
    ) async throws -> String {
        let clock = SuspendingClock()
        let deadline = clock.now + .seconds(90)
        while clock.now < deadline {
            try Task.checkCancellation()
            if let serial = await resolvedSerial(for: udid),
                await isBootCompleted(sdk: sdk, serial: serial)
            {
                return serial
            }
            if !process.isRunning {
                // Give adb one final check in case the emulator handed off.
                if let serial = await resolvedSerial(for: udid),
                    await isBootCompleted(sdk: sdk, serial: serial)
                {
                    return serial
                }
                throw CortaIPCError(
                    code: "ANDROID_BOOT_FAILED",
                    message: "Android emulator '\(targetName)' exited before completing boot.")
            }
            try await Task.sleep(for: .milliseconds(600))
        }
        throw CortaIPCError(
            code: "ANDROID_BOOT_TIMEOUT",
            message: "Android emulator '\(targetName)' did not finish booting within 90 seconds.")
    }

    static func isBootCompleted(sdk: AndroidSDKPaths, serial: String) async -> Bool {
        guard let output = try? await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"],
            environment: sdk.environment,
            timeoutSeconds: 4),
            output.status == 0
        else { return false }
        let value = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value == "1"
    }

    /// Host ABI the emulator can run with Hypervisor.framework / HVF or the
    /// Intel equivalent. Apple silicon uses arm64 images only.
    static var preferredABI: String {
        #if arch(arm64)
            "arm64-v8a"
        #else
            "x86_64"
        #endif
    }

    static func isHardwareAcceleratedABI(_ abi: String) -> Bool {
        #if arch(arm64)
            abi.hasPrefix("arm64")
        #else
            abi == "x86_64" || abi == "x86"
        #endif
    }

    /// `-accel on` refuses to start without the host hypervisor. `-gpu host`
    /// selects the Mac GPU, which on Apple silicon is the Metal backend.
    static func launchArguments(
        avdName: String, profile: AndroidPerformance = .standard, resizable: Bool = false
    ) -> [String] {
        // Emulator 37 acknowledges setDisplayMode with -no-window but lacks
        // the Qt display controller. Keep that controller hidden on resizable AVDs.
        let display = resizable ? ["-qt-hide-window", "-no-mouse-reposition"] : ["-no-window"]
        return ["-avd", avdName] + display + [
            "-grpc", "0", "-grpc-use-jwt",
            "-accel", "on",
            "-gpu", "host",
            "-no-audio",
            "-no-boot-anim",
            "-no-snapshot-save",
        ] + profile.arguments
    }

    static func shutdown(
        udid: String, expecting launch: SimulatorLifecycleTracker.AndroidLaunch? = nil
    ) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let name = avdName(from: udid)
        else { throw unconfirmedShutdown }
        guard let serial = try await liveSerial(named: name, sdk: sdk) else {
            serialByAVDCache.withLock { _ = $0.removeValue(forKey: name) }
            return
        }
        try Task.checkCancellation()
        let check = try await runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "emu", "avd", "name"],
            environment: sdk.environment, timeoutSeconds: 4)
        guard launch?.matches(serial) != false, check.status == 0,
            String(decoding: check.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline).first == Substring(name) else {
            throw CortaIPCError(code: "DEVICE_CHANGED", message: "Emulator identity changed before shutdown.")
        }
        try Task.checkCancellation()
        AndroidEmulatorInput.shared.invalidate(serial: serial)
        screenSizeBySerialCache.withLock { _ = $0.removeValue(forKey: serial) }
        let result = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "emu", "kill"],
            environment: sdk.environment,
            timeoutSeconds: 8)
        guard result.status == 0 else {
            throw CortaIPCError(code: "SHUTDOWN_FAILED", message: "Android shutdown failed.")
        }
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: name) }
        cacheGeometry(nil, for: udid)
        try await waitForShutdown { try await liveSerial(named: name, sdk: sdk) }
    }

    static func shutdownBlocking(
        udid: String, expecting launch: SimulatorLifecycleTracker.AndroidLaunch, timeoutSeconds: Double = 2.5
    ) {
        guard let sdk = AndroidSDKLocator.locate(),
            let name = avdName(from: udid),
            let serial = serialByAVDCache.withLock({ $0[name] })
        else { return }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let check = Process()
        check.executableURL = URL(fileURLWithPath: sdk.adbPath)
        check.arguments = ["-s", serial, "emu", "avd", "name"]
        check.environment = sdk.environment
        let pipe = Pipe()
        check.standardOutput = pipe
        check.standardError = FileHandle.nullDevice
        guard (try? check.run()) != nil else { return }
        while check.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.025) }
        if check.isRunning { check.terminate(); return }
        guard launch.matches(serial), check.terminationStatus == 0, Date() < deadline,
            String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
                .split(whereSeparator: \.isNewline).first == Substring(name) else { return }
        AndroidEmulatorInput.shared.invalidate(serial: serial)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sdk.adbPath)
        process.arguments = ["-s", serial, "emu", "kill"]
        process.environment = sdk.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        }
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: name) }
        cacheGeometry(nil, for: udid)
    }

    static func restart(udid: String) async throws {
        try await SimulatorBootQueue.shared.perform {
            try await shutdown(udid: udid)
            try Task.checkCancellation()
            _ = try await startAVD(udid: udid)
        }
    }

    /// Only covers the matching entries from this listing. A failed directory
    /// removal may already have removed some of its contents.
    enum EraseResult: Sendable, Equatable {
        case noMatches, removed, partial, failed, unreadable
    }

    @discardableResult
    static func erase(
        udid: String, avdRootOverride: URL? = nil,
        remove: @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) async throws -> EraseResult {
        let target = try await stoppedTarget(udid: udid, rootOverride: avdRootOverride)
        let avdDir = target.directory
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: avdDir, includingPropertiesForKeys: nil)
        } catch {
            return .unreadable
        }
        var removed = false
        var failed = false
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("userdata-qemu.img")
                || name.hasPrefix("cache.img")
                || name.hasPrefix("encryptionkey.img")
                || name == "snapshots"
            else { continue }
            do {
                try remove(item)
                removed = true
            } catch {
                failed = true
            }
        }
        if failed { return removed ? .partial : .failed }
        return removed ? .removed : .noMatches
    }
}
