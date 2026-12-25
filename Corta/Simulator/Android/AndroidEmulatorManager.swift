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

/// Metadata parsed from an AVD's `.ini` and `.avd/config.ini` files.
nonisolated struct AndroidAVDMetadata: Sendable, Equatable {
    let avdName: String
    let displayName: String
    let apiLevel: String
    let avdDirectoryURL: URL
    let iniURL: URL
    let lcdWidth: Int
    let lcdHeight: Int
    let lcdDensity: Int
    var skinName: String? = nil
    var skinPath: String? = nil
    var deviceName: String? = nil
    var abi: String? = nil

    var isTablet: Bool {
        let smallestWidthDp = (min(lcdWidth, lcdHeight) * 160) / max(1, lcdDensity)
        return smallestWidthDp >= 600
    }
}

/// Hardware profile preset for creating new Android Virtual Devices without
/// requiring `avdmanager` or Java.
nonisolated struct AndroidDevicePreset: Sendable, Hashable, Identifiable {
    let id: String
    let name: String
    let lcdWidth: Int
    let lcdHeight: Int
    let lcdDensity: Int
    let ramMB: Int
    let isTablet: Bool

    static let presets: [AndroidDevicePreset] = [
        AndroidDevicePreset(
            id: "medium_phone",
            name: "Medium Phone",
            lcdWidth: 1080,
            lcdHeight: 2400,
            lcdDensity: 420,
            ramMB: 2048,
            isTablet: false),
        AndroidDevicePreset(
            id: "compact_phone",
            name: "Compact Phone",
            lcdWidth: 1080,
            lcdHeight: 2280,
            lcdDensity: 420,
            ramMB: 2048,
            isTablet: false),
        AndroidDevicePreset(
            id: "large_phone",
            name: "Large Phone",
            lcdWidth: 1344,
            lcdHeight: 2992,
            lcdDensity: 480,
            ramMB: 3072,
            isTablet: false),
        AndroidDevicePreset(
            id: "medium_tablet",
            name: "Medium Tablet",
            lcdWidth: 2560,
            lcdHeight: 1600,
            lcdDensity: 320,
            ramMB: 3072,
            isTablet: true),
    ]
}

/// Zero-dependency Android Emulator backend driven directly by `adb`,
/// `emulator`, and `aapt2` with strict argument arrays and zero residue.
nonisolated enum AndroidEmulatorManager {
    static let udidPrefix = "android:"
    private static let logger = Logger(subsystem: "dev.noahqin.Corta", category: "android-emulator")
    private static let serialByAVDCache = Mutex<[String: String]>([:])
    private static let metadataByAVDCache = Mutex<[String: AndroidAVDMetadata]>([:])
    private static let screenSizeBySerialCache = Mutex<[String: CGSize]>([:])
    private static let cachedCornerRadii = Mutex<[String: SimulatorCornerRadii]>([:])

    private static let contentSizeFontScales: [SimulatorContentSize: Double] = [
        .extraSmall: 0.85,
        .small: 0.90,
        .medium: 0.95,
        .large: 1.00,
        .extraLarge: 1.10,
        .extraExtraLarge: 1.15,
        .extraExtraExtraLarge: 1.25,
        .accessibilityMedium: 1.35,
        .accessibilityLarge: 1.50,
        .accessibilityExtraLarge: 1.65,
        .accessibilityExtraExtraLarge: 1.80,
        .accessibilityExtraExtraExtraLarge: 2.00,
    ]

    static func makeUDID(avdName: String) -> String {
        "\(udidPrefix)\(avdName)"
    }

    static func avdName(from udid: String) -> String? {
        guard udid.hasPrefix(udidPrefix) else { return nil }
        let name = String(udid.dropFirst(udidPrefix.count))
        // The name becomes a path under the AVD root, so it must stay one
        // component of it.
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return name
    }

    static func isAndroidUDID(_ udid: String) -> Bool {
        udid.hasPrefix(udidPrefix)
    }

    static func metadata(for udid: String) -> AndroidAVDMetadata? {
        guard let name = avdName(from: udid) else { return nil }
        return metadataByAVDCache.withLock { $0[name] }
    }

    static func avdDirectoryURL(for udid: String) -> URL? {
        guard let name = avdName(from: udid) else { return nil }
        if let cached = metadataByAVDCache.withLock({ $0[name]?.avdDirectoryURL }) {
            return cached
        }
        guard let sdk = AndroidSDKLocator.locate() else { return nil }
        let iniURL = sdk.avdRootDirectory.appendingPathComponent("\(name).ini")
        if let text = try? String(contentsOf: iniURL, encoding: .utf8) {
            let props = parseIniProperties(text)
            if let path = props["path"], !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return sdk.avdRootDirectory.appendingPathComponent("\(name).avd", isDirectory: true)
    }

    static func cachedSerial(for udid: String) -> String? {
        guard let name = avdName(from: udid) else { return nil }
        return serialByAVDCache.withLock { $0[name] }
    }

    // MARK: - Pure unit-testable parsers

    static func parseIniProperties(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix(";"),
                let eq = trimmed.firstIndex(of: "=")
            else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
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

    // MARK: - Device discovery & lifecycle

    static func listDevices() async -> [CortaIPCDevice] {
        guard let sdk = AndroidSDKLocator.locate() else { return [] }
        let fm = FileManager.default

        var metadataList: [AndroidAVDMetadata] = []
        if let entries = try? fm.contentsOfDirectory(
            at: sdk.avdRootDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])
        {
            for entry in entries where entry.pathExtension == "ini" {
                let avdName = entry.deletingPathExtension().lastPathComponent
                guard !avdName.isEmpty,
                    let iniText = try? String(contentsOf: entry, encoding: .utf8)
                else { continue }
                let iniProps = parseIniProperties(iniText)
                let avdDir: URL
                if let explicitPath = iniProps["path"], !explicitPath.isEmpty {
                    avdDir = URL(fileURLWithPath: explicitPath, isDirectory: true)
                } else {
                    avdDir = sdk.avdRootDirectory.appendingPathComponent("\(avdName).avd", isDirectory: true)
                }
                let configURL = avdDir.appendingPathComponent("config.ini")
                let configProps = (try? String(contentsOf: configURL, encoding: .utf8))
                    .map(parseIniProperties) ?? [:]

                let displayName = configProps["avd.ini.displayname"]
                    .flatMap { $0.isEmpty ? nil : $0 }
                    ?? avdName.replacingOccurrences(of: "_", with: " ")
                let targetRaw = iniProps["target"] ?? ""
                let apiLevel = targetRaw.hasPrefix("android-")
                    ? String(targetRaw.dropFirst("android-".count))
                    : (configProps["image.sysdir.1"].flatMap(extractAPILevel(fromSysdir:)) ?? "?")
                let width = Int(configProps["hw.lcd.width"] ?? "") ?? 1080
                let height = Int(configProps["hw.lcd.height"] ?? "") ?? 2400
                let density = Int(configProps["hw.lcd.density"] ?? "") ?? 420
                let skinName = configProps["skin.name"].flatMap { $0.isEmpty ? nil : $0 }
                let skinPath = configProps["skin.path"].flatMap { $0.isEmpty ? nil : $0 }
                let deviceName = configProps["hw.device.name"].flatMap { $0.isEmpty ? nil : $0 }
                let abi = configProps["abi.type"].flatMap { $0.isEmpty ? nil : $0 }
                    ?? configProps["image.sysdir.1"].flatMap(abi(fromSysdir:))

                metadataList.append(AndroidAVDMetadata(
                    avdName: avdName,
                    displayName: displayName,
                    apiLevel: apiLevel,
                    avdDirectoryURL: avdDir,
                    iniURL: entry,
                    lcdWidth: width,
                    lcdHeight: height,
                    lcdDensity: density,
                    skinName: skinName,
                    skinPath: skinPath,
                    deviceName: deviceName,
                    abi: abi))
            }
        }

        // Map online emulator serials -> AVD names.
        var serialMap: [String: String] = [:]
        if let output = try? await runProcess(
            executable: sdk.adbPath,
            arguments: ["devices"],
            environment: sdk.environment,
            timeoutSeconds: 6),
            output.status == 0
        {
            let online = parseADBDevicesOutput(String(decoding: output.stdout, as: UTF8.self))
            for entry in online where entry.state == "device" {
                if let nameOut = try? await runProcess(
                    executable: sdk.adbPath,
                    arguments: ["-s", entry.serial, "emu", "avd", "name"],
                    environment: sdk.environment,
                    timeoutSeconds: 4),
                    nameOut.status == 0
                {
                    let nameText = String(decoding: nameOut.stdout, as: UTF8.self)
                    if let first = nameText
                        .split(whereSeparator: \.isNewline)
                        .map({ $0.trimmingCharacters(in: .whitespaces) })
                        .first(where: { !$0.isEmpty && $0 != "OK" })
                    {
                        serialMap[first] = entry.serial
                    }
                }
            }
        }

        serialByAVDCache.withLock { $0 = serialMap }
        metadataByAVDCache.withLock { cache in
            cache.removeAll(keepingCapacity: true)
            for item in metadataList {
                cache[item.avdName] = item
            }
        }

        let devices = metadataList.map { meta in
            CortaIPCDevice(
                udid: makeUDID(avdName: meta.avdName),
                name: meta.displayName,
                runtime: "Android \(meta.apiLevel)",
                state: serialMap[meta.avdName] != nil ? "Booted" : "Shutdown",
                platform: "android")
        }

        return devices.sorted { lhs, rhs in
            let lhsBooted = lhs.state == "Booted"
            let rhsBooted = rhs.state == "Booted"
            if lhsBooted != rhsBooted { return lhsBooted }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.udid < rhs.udid
        }
    }

    static func resolvedSerial(for udid: String) async -> String? {
        guard let targetName = avdName(from: udid) else { return nil }
        if let cached = serialByAVDCache.withLock({ $0[targetName] }) {
            return cached
        }
        _ = await listDevices()
        return serialByAVDCache.withLock { $0[targetName] }
    }

    @discardableResult
    static func bootIfNeeded(udid: String) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK (adb/emulator) was not found.")
        }
        guard let targetName = avdName(from: udid) else {
            throw CortaIPCError(code: "INVALID_DEVICE", message: "Invalid Android AVD identifier: \(udid)")
        }

        if let existing = await resolvedSerial(for: udid),
            await isBootCompleted(sdk: sdk, serial: existing)
        {
            return existing
        }

        if let abi = metadata(for: udid)?.abi ?? abi(forAVD: targetName, sdk: sdk),
            !isHardwareAcceleratedABI(abi)
        {
            throw CortaIPCError(
                code: "ANDROID_IMAGE_UNSUPPORTED",
                message:
                    "Android emulator '\(targetName)' uses \(abi). On this Mac Corta launches only \(preferredABI) system images, which can run with hardware acceleration.")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: sdk.emulatorPath)
        process.arguments = launchArguments(avdName: targetName)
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

        let clock = SuspendingClock()
        let deadline = clock.now + .seconds(90)
        while clock.now < deadline {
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
            try? await Task.sleep(for: .milliseconds(600))
        }
        throw CortaIPCError(
            code: "ANDROID_BOOT_TIMEOUT",
            message: "Android emulator '\(targetName)' did not finish booting within 90 seconds.")
    }

    private static func isBootCompleted(sdk: AndroidSDKPaths, serial: String) async -> Bool {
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
    static func launchArguments(avdName: String) -> [String] {
        [
            "-avd", avdName,
            "-no-window",
            "-accel", "on",
            "-gpu", "host",
            "-no-audio",
            "-no-boot-anim",
            "-no-snapshot-save",
        ]
    }

    static func shutdown(udid: String) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let name = avdName(from: udid)
        else { return }
        guard let serial = await resolvedSerial(for: udid) else { return }
        AndroidEmulatorInput.shared.invalidate(serial: serial)
        screenSizeBySerialCache.withLock { _ = $0.removeValue(forKey: serial) }
        _ = try? await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "emu", "kill"],
            environment: sdk.environment,
            timeoutSeconds: 8)
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: name) }
        cacheDisplayCornerRadii(nil, for: udid)
    }

    static func shutdownBlocking(udid: String, timeoutSeconds: Double = 2.5) {
        guard let sdk = AndroidSDKLocator.locate(),
            let name = avdName(from: udid),
            let serial = serialByAVDCache.withLock({ $0[name] })
        else { return }
        AndroidEmulatorInput.shared.invalidate(serial: serial)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sdk.adbPath)
        process.arguments = ["-s", serial, "emu", "kill"]
        process.environment = sdk.environment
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
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: name) }
        cacheDisplayCornerRadii(nil, for: udid)
    }

    static func restart(udid: String) async throws {
        try? await shutdown(udid: udid)
        let clock = SuspendingClock()
        let waitEnd = clock.now + .seconds(8)
        while clock.now < waitEnd {
            if await resolvedSerial(for: udid) == nil { break }
            try? await Task.sleep(for: .milliseconds(400))
        }
        _ = try await bootIfNeeded(udid: udid)
    }

    static func erase(udid: String, avdRootOverride: URL? = nil) async throws {
        guard let avdName = avdName(from: udid) else {
            throw CortaIPCError(code: "INVALID_DEVICE", message: "Invalid Android AVD identifier: \(udid)")
        }
        if avdRootOverride == nil {
            try? await shutdown(udid: udid)
        }
        let avdDir: URL
        if let root = avdRootOverride {
            avdDir = root.appendingPathComponent("\(avdName).avd", isDirectory: true)
        } else if let resolved = avdDirectoryURL(for: udid) {
            avdDir = resolved
        } else {
            throw CortaIPCError(code: "DEVICE_NOT_FOUND", message: "Could not locate AVD directory for \(avdName).")
        }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: avdDir, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix("userdata-qemu.img")
                || name.hasPrefix("cache.img")
                || name.hasPrefix("encryptionkey.img")
                || name == "snapshots"
            {
                try? fm.removeItem(at: item)
            }
        }
    }

    static func createAVD(
        name: String,
        preset: AndroidDevicePreset,
        systemImage: AndroidSystemImage,
        avdRootOverride: URL? = nil
    ) async throws -> String {
        let trimmed = String(String.UnicodeScalarView(
            name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "AVD name cannot be empty.")
        }
        guard isHardwareAcceleratedABI(systemImage.abi) else {
            throw CortaIPCError(
                code: "ANDROID_IMAGE_UNSUPPORTED",
                message:
                    "Corta creates Android devices only from \(preferredABI) system images, which can run with hardware acceleration.")
        }
        let avdRoot: URL
        if let avdRootOverride {
            avdRoot = avdRootOverride
        } else if let sdk = AndroidSDKLocator.locate() {
            avdRoot = sdk.avdRootDirectory
        } else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: avdRoot, withIntermediateDirectories: true)

        let baseID = sanitizeAVDIdentifier(trimmed)
        var avdID = baseID
        var suffix = 2
        while fm.fileExists(atPath: avdRoot.appendingPathComponent("\(avdID).ini").path)
            || fm.fileExists(atPath: avdRoot.appendingPathComponent("\(avdID).avd").path)
        {
            avdID = "\(baseID)_\(suffix)"
            suffix += 1
        }

        let avdDir = avdRoot.appendingPathComponent("\(avdID).avd", isDirectory: true)
        try fm.createDirectory(at: avdDir, withIntermediateDirectories: true)

        let cpuArch = systemImage.abi.hasPrefix("arm64") ? "arm64" : "x86_64"
        let playStore = systemImage.tag.contains("playstore") ? "true" : "false"
        let sysdir = systemImage.relativeSysdir.hasSuffix("/")
            ? systemImage.relativeSysdir
            : systemImage.relativeSysdir + "/"

        let configINI = """
            AvdId=\(avdID)
            PlayStore.enabled=\(playStore)
            abi.type=\(systemImage.abi)
            avd.ini.displayname=\(trimmed)
            avd.ini.encoding=UTF-8
            disk.dataPartition.size=10G
            fastboot.forceFastBoot=yes
            hw.accelerometer=yes
            hw.audioInput=no
            hw.audioOutput=no
            hw.battery=yes
            hw.cpu.arch=\(cpuArch)
            hw.cpu.ncore=4
            hw.gps=yes
            hw.gpu.enabled=yes
            hw.gpu.mode=host
            hw.gyroscope=yes
            hw.initialOrientation=portrait
            hw.keyboard=yes
            hw.lcd.density=\(preset.lcdDensity)
            hw.lcd.height=\(preset.lcdHeight)
            hw.lcd.width=\(preset.lcdWidth)
            hw.mainKeys=no
            hw.ramSize=\(preset.ramMB)
            hw.sdCard=yes
            image.sysdir.1=\(sysdir)
            tag.id=\(systemImage.tag)
            """
        try configINI.write(
            to: avdDir.appendingPathComponent("config.ini"),
            atomically: true,
            encoding: .utf8)

        let rootINI = """
            avd.ini.encoding=UTF-8
            path=\(avdDir.path)
            path.rel=avd/\(avdID).avd
            target=android-\(systemImage.apiLevel)
            """
        try rootINI.write(
            to: avdRoot.appendingPathComponent("\(avdID).ini"),
            atomically: true,
            encoding: .utf8)

        return makeUDID(avdName: avdID)
    }

    static func deleteAVD(udid: String, avdRootOverride: URL? = nil) async throws {
        guard let avdName = avdName(from: udid) else {
            throw CortaIPCError(code: "INVALID_DEVICE", message: "Invalid Android AVD identifier: \(udid)")
        }
        if avdRootOverride == nil {
            try? await shutdown(udid: udid)
        }
        let avdRoot: URL
        if let avdRootOverride {
            avdRoot = avdRootOverride
        } else if let sdk = AndroidSDKLocator.locate() {
            avdRoot = sdk.avdRootDirectory
        } else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        let fm = FileManager.default
        let iniURL = avdRoot.appendingPathComponent("\(avdName).ini")
        let avdDir = avdRoot.appendingPathComponent("\(avdName).avd", isDirectory: true)
        if fm.fileExists(atPath: avdDir.path) {
            try fm.removeItem(at: avdDir)
        }
        if fm.fileExists(atPath: iniURL.path) {
            try fm.removeItem(at: iniURL)
        }
        metadataByAVDCache.withLock { _ = $0.removeValue(forKey: avdName) }
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: avdName) }
        cacheDisplayCornerRadii(nil, for: udid)
    }

    // MARK: - Screenshots, preview, & video recording

    static func captureScreenshot(
        udid: String,
        outputPath: String?
    ) async throws -> (path: String, width: Int, height: Int) {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let destinationURL: URL
        if let outputPath, !outputPath.isEmpty {
            destinationURL = try SimulatorTempStorage.validateOutputPath(outputPath)
        } else {
            destinationURL = try SimulatorTempStorage.shared.makeUniqueScreenshotURL()
        }
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "exec-out", "screencap", "-p"],
            environment: sdk.environment,
            timeoutSeconds: 15)
        guard output.status == 0, !output.stdout.isEmpty else {
            throw processError(code: "ADB_SCREENSHOT_FAILED", stderr: output.stderr, fallback: "Failed to capture Android screenshot.")
        }
        try output.stdout.write(to: destinationURL, options: .atomic)
        let dims = imageDimensions(at: destinationURL)
        return (destinationURL.path, dims.width, dims.height)
    }

    static func captureScreenshotToDesktop(udid: String) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let destinationURL = uniqueDesktopURL(extension: "png")
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "exec-out", "screencap", "-p"],
            environment: sdk.environment,
            timeoutSeconds: 15)
        guard output.status == 0, !output.stdout.isEmpty else {
            throw processError(code: "ADB_SCREENSHOT_FAILED", stderr: output.stderr, fallback: "Failed to save Android screenshot.")
        }
        try output.stdout.write(to: destinationURL, options: .atomic)
        return destinationURL.path
    }

    static func capturePreviewImage(udid: String) async throws -> NSImage? {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else { return nil }
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "exec-out", "screencap", "-p"],
            environment: sdk.environment,
            timeoutSeconds: 10)
        guard output.status == 0, !output.stdout.isEmpty else { return nil }
        return NSImage(data: output.stdout)
    }

    static func startRecordingToDesktop(udid: String) async throws -> AndroidVideoRecorder {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let remotePath = "/sdcard/.corta_rec.mp4"
        let destinationURL = uniqueDesktopURL(extension: "mp4")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: sdk.adbPath)
        process.arguments = ["-s", serial, "shell", "screenrecord", "--bit-rate", "8000000", remotePath]
        process.environment = sdk.environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw CortaIPCError(
                code: "ADB_RECORD_FAILED",
                message: "Failed to start Android screen recording: \(error.localizedDescription)")
        }
        return AndroidVideoRecorder(
            sdk: sdk,
            serial: serial,
            remotePath: remotePath,
            outputURL: destinationURL,
            process: process)
    }

    // MARK: - Touch, swipe, hardware keys, & keyboard

    private static let gestureStart = Mutex<(point: CGPoint, time: ContinuousClock.Instant)?>(nil)

    /// A touch from the sidebar, in the panel's natural orientation.
    static func enqueueTouch(
        udid: String,
        normalizedPoint: CGPoint,
        phase: SimulatorHIDBridge.TouchPhase
    ) {
        guard let serial = cachedSerial(for: udid) else { return }
        let start = gestureStart.withLock { start -> (point: CGPoint, time: ContinuousClock.Instant)? in
            if phase == .began { start = (normalizedPoint, .now) }
            defer { if phase == .ended { start = nil } }
            return start
        }
        let pixel = panelPixel(normalizedPoint, size: panelSize(for: udid))
        var fallback: (@Sendable () -> Void)?
        if phase == .ended, let start {
            fallback = { sendAsShellGesture(udid: udid, from: start, to: normalizedPoint) }
        }
        AndroidEmulatorInput.shared.send(
            serial: serial,
            .touch(x: pixel.x, y: pixel.y, pressed: phase != .ended, isDrag: phase == .moved),
            onUnavailable: fallback)
    }

    static func panelSize(for udid: String) -> CGSize {
        if let meta = metadata(for: udid), meta.lcdWidth > 0, meta.lcdHeight > 0 {
            return CGSize(width: meta.lcdWidth, height: meta.lcdHeight)
        }
        return CGSize(width: 1080, height: 2400)
    }

    static func panelPixel(_ normalized: CGPoint, size: CGSize) -> (x: Int, y: Int) {
        let x = Int((min(max(normalized.x, 0), 1) * size.width).rounded())
        let y = Int((min(max(normalized.y, 0), 1) * size.height).rounded())
        return (min(x, max(0, Int(size.width) - 1)), min(y, max(0, Int(size.height) - 1)))
    }

    /// Without the emulator's control service a drag can only be replayed
    /// through `input` once it ends.
    private static func sendAsShellGesture(
        udid: String,
        from start: (point: CGPoint, time: ContinuousClock.Instant),
        to end: CGPoint
    ) {
        let held = start.time.duration(to: .now)
        Task {
            let size = panelSize(for: udid)
            if hypot(end.x - start.point.x, end.y - start.point.y) < 0.025 {
                try? await tap(udid: udid, normalizedPoint: end, screenSize: size)
            } else {
                let seconds = Double(held.components.seconds)
                    + Double(held.components.attoseconds) / 1e18
                try? await swipe(
                    udid: udid, from: start.point, to: end,
                    duration: min(max(seconds, 0.12), 1.5), screenSize: size)
            }
        }
    }

    static func tap(udid: String, normalizedPoint: CGPoint, screenSize: CGSize? = nil) async throws {
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let size = await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
        let px = Int((min(max(normalizedPoint.x, 0), 1) * size.width).rounded())
        let py = Int((min(max(normalizedPoint.y, 0), 1) * size.height).rounded())
        try await runADBInput(serial: serial, ["tap", "\(px)", "\(py)"])
    }

    static func swipe(
        udid: String,
        from: CGPoint,
        to: CGPoint,
        duration: Double = 0.28,
        screenSize: CGSize? = nil
    ) async throws {
        guard let serial = await resolvedSerial(for: udid) else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let size = await resolveDisplayPixelSize(serial: serial, udid: udid, hint: screenSize)
        let x1 = Int((min(max(from.x, 0), 1) * size.width).rounded())
        let y1 = Int((min(max(from.y, 0), 1) * size.height).rounded())
        let x2 = Int((min(max(to.x, 0), 1) * size.width).rounded())
        let y2 = Int((min(max(to.y, 0), 1) * size.height).rounded())
        let ms = max(50, min(5000, Int((duration * 1000).rounded())))
        try await runADBInput(serial: serial, ["swipe", "\(x1)", "\(y1)", "\(x2)", "\(y2)", "\(ms)"])
    }

    private static func runADBInput(serial: String, _ arguments: [String]) async throws {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "input"] + arguments,
            environment: sdk.environment,
            timeoutSeconds: 10)
        guard output.status == 0 else {
            throw processError(
                code: "ADB_INPUT_FAILED", stderr: output.stderr, fallback: "Failed to send Android input.")
        }
    }

    /// A button on the device or its navigation bar. `key` is the W3C name the
    /// emulator takes; `keyCode` serves the `adb` fallback.
    enum HardwareKey: CaseIterable, Sendable {
        case power, volumeUp, volumeDown, back, home, overview

        var key: String {
            switch self {
            case .power: "Power"
            case .volumeUp: "AudioVolumeUp"
            case .volumeDown: "AudioVolumeDown"
            case .back: "GoBack"
            case .home: "GoHome"
            case .overview: "AppSwitch"
            }
        }

        var keyCode: Int {
            switch self {
            case .power: 26
            case .volumeUp: 24
            case .volumeDown: 25
            case .back: 4
            case .home: 3
            case .overview: 187
            }
        }
    }

    /// Sends a press, or one half of it so a held button long-presses.
    static func press(
        udid: String, _ button: HardwareKey,
        action: AndroidEmulatorMessages.KeyAction = .press
    ) {
        sendKey(
            udid: udid, key: button.key, action: action,
            fallbackKeyCode: action == .down ? nil : button.keyCode)
    }

    private static func sendKey(
        udid: String, key: String, action: AndroidEmulatorMessages.KeyAction,
        fallbackKeyCode: Int?
    ) {
        dispatch(udid: udid, .key(key, action)) { serial in
            guard let fallbackKeyCode else { return }
            Task { try? await runADBInput(serial: serial, ["keyevent", "\(fallbackKeyCode)"]) }
        }
    }

    private static func dispatch(
        udid: String, _ event: AndroidEmulatorInput.Event,
        onUnavailable: @escaping @Sendable (String) -> Void
    ) {
        if let serial = cachedSerial(for: udid) {
            AndroidEmulatorInput.shared.send(serial: serial, event) { onUnavailable(serial) }
            return
        }
        Task {
            guard let serial = await resolvedSerial(for: udid) else { return }
            AndroidEmulatorInput.shared.send(serial: serial, event) { onUnavailable(serial) }
        }
    }

    static func sendMacKeyEvent(udid: String, keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) {
        let special: (key: String, keyCode: Int)? = switch keyCode {
        case 36, 76: ("Enter", 66)
        case 51: ("Backspace", 67)
        case 117: ("Delete", 112)
        case 48: ("Tab", 61)
        case 53: ("Escape", 111)
        case 126: ("ArrowUp", 19)
        case 125: ("ArrowDown", 20)
        case 123: ("ArrowLeft", 21)
        case 124: ("ArrowRight", 22)
        default: nil
        }

        if let special {
            sendKey(udid: udid, key: special.key, action: .press, fallbackKeyCode: special.keyCode)
            return
        }
        guard !modifiers.contains(.command), !modifiers.contains(.control),
            let characters
        else { return }
        let text = printableASCII(characters)
        guard !text.isEmpty else { return }
        dispatch(udid: udid, .text(text)) { serial in
            // `input text` runs in the device's shell: quote it, and spell
            // spaces the way `input` expects.
            let escaped = text
                .replacingOccurrences(of: "'", with: "'\\''")
                .replacingOccurrences(of: " ", with: "%s")
            Task { try? await runADBInput(serial: serial, ["text", "'\(escaped)'"]) }
        }
    }

    static func printableASCII(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { (0x20...0x7E).contains($0.value) }))
    }

    static func resolveDisplayPixelSize(serial: String, udid: String, hint: CGSize?) async -> CGSize {
        if let hint, hint.width >= 100, hint.height >= 100 {
            return hint
        }
        if let cached = screenSizeBySerialCache.withLock({ $0[serial] }) {
            return cached
        }
        if let sdk = AndroidSDKLocator.locate(),
            let out = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", serial, "shell", "wm", "size"],
                environment: sdk.environment,
                timeoutSeconds: 4),
            out.status == 0
        {
            let text = String(decoding: out.stdout, as: UTF8.self)
            let targetLine = text.split(whereSeparator: \.isNewline)
                .map { String($0) }
                .last(where: { $0.contains("size:") }) ?? text
            if let range = targetLine.range(of: #"\d+x\d+"#, options: .regularExpression) {
                let parts = targetLine[range].split(separator: "x").compactMap { Double($0) }
                if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                    let size = CGSize(width: parts[0], height: parts[1])
                    screenSizeBySerialCache.withLock { $0[serial] = size }
                    return size
                }
            }
        }
        if let meta = metadata(for: udid), meta.lcdWidth > 0, meta.lcdHeight > 0 {
            return CGSize(width: meta.lcdWidth, height: meta.lcdHeight)
        }
        return CGSize(width: 1080, height: 2400)
    }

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

    static func cachedDisplayCornerRadii(for udid: String) -> SimulatorCornerRadii? {
        cachedCornerRadii.withLock { $0[udid] }
    }

    static func cacheDisplayCornerRadii(_ radii: SimulatorCornerRadii?, for udid: String) {
        cachedCornerRadii.withLock { store in
            if let radii {
                store[udid] = radii
            } else {
                store.removeValue(forKey: udid)
            }
        }
    }

    /// Reads the physical rounded corner radii (in natural panel pixels)
    /// reported by Android's `dumpsys display`, returning `nil` for generic
    /// AVDs that have no built-in corner mask.
    static func displayCornerRadii(for udid: String, serial: String? = nil) async -> SimulatorCornerRadii? {
        guard let sdk = AndroidSDKLocator.locate() else { return nil }
        let resolved: String?
        if let serial {
            resolved = serial
        } else {
            resolved = await resolvedSerial(for: udid)
        }
        guard let resolved,
            let out = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", resolved, "shell", "dumpsys", "display"],
                environment: sdk.environment,
                timeoutSeconds: 4),
            out.status == 0
        else { return nil }
        let text = String(decoding: out.stdout, as: UTF8.self)
        if let radii = parseDisplayCornerRadii(from: text) {
            cacheDisplayCornerRadii(radii, for: udid)
            return radii
        }
        return nil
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
            throw processError(code: "ADB_ROTATE_FAILED", stderr: result.stderr, fallback: "Failed to rotate Android emulator.")
        }
        return next
    }

    static func fetchInspectorState(udid: String) async -> SimulatorInspectorState {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else { return SimulatorInspectorState() }

        async let nightOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "cmd", "uimode", "night"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let fontOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "system", "font_scale"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let contrastOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "secure", "high_text_contrast_enabled"],
            environment: sdk.environment,
            timeoutSeconds: 4)
        async let animOut = try? runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "settings", "get", "global", "animator_duration_scale"],
            environment: sdk.environment,
            timeoutSeconds: 4)

        var state = SimulatorInspectorState()
        if let out = await nightOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).lowercased()
            state.appearance = text.contains("yes") ? .dark : .light
        }
        if let out = await fontOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let scale = Double(text) {
                state.contentSize = nearestContentSize(forFontScale: scale)
            }
        }
        if let out = await contrastOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            state.increaseContrast = (text == "1")
        }
        if let out = await animOut, out.status == 0 {
            let text = String(decoding: out.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if let scale = Double(text) {
                state.reduceMotion = (scale == 0)
            }
        }
        return state
    }

    private static func nearestContentSize(forFontScale scale: Double) -> SimulatorContentSize {
        contentSizeFontScales.min { abs($0.value - scale) < abs($1.value - scale) }?.key ?? .large
    }

    static func setAppearance(udid: String, appearance: SimulatorAppearance) async throws {
        try await runADBSetting(
            udid: udid,
            shellArgs: ["cmd", "uimode", "night", appearance == .dark ? "yes" : "no"],
            fallbackError: "Failed to set Android appearance.")
    }

    static func setContentSize(udid: String, size: SimulatorContentSize) async throws {
        let scale = contentSizeFontScales[size] ?? 1.0
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), scale)
        try await runADBSetting(
            udid: udid,
            shellArgs: ["settings", "put", "system", "font_scale", formatted],
            fallbackError: "Failed to set Android font scale.")
    }

    static func setIncreaseContrast(udid: String, enabled: Bool) async throws {
        try await runADBSetting(
            udid: udid,
            shellArgs: ["settings", "put", "secure", "high_text_contrast_enabled", enabled ? "1" : "0"],
            fallbackError: "Failed to update Android high contrast setting.")
    }

    static func setReduceMotion(udid: String, enabled: Bool) async throws {
        let value = enabled ? "0" : "1"
        try await setAnimationScales(udid: udid, value: value)
    }

    static func setSlowAnimations(udid: String, enabled: Bool) async throws {
        let value = enabled ? "5" : "1"
        try await setAnimationScales(udid: udid, value: value)
    }

    private static func setAnimationScales(udid: String, value: String) async throws {
        for key in ["animator_duration_scale", "transition_animation_scale", "window_animation_scale"] {
            try await runADBSetting(
                udid: udid,
                shellArgs: ["settings", "put", "global", key, value],
                fallbackError: "Failed to update Android animation scale.")
        }
    }

    static func setLocation(udid: String, latitude: Double, longitude: Double) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let args = ["-s", serial] + formatGeoFixCommand(latitude: latitude, longitude: longitude)
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: args,
            environment: sdk.environment,
            timeoutSeconds: 6)
        guard out.status == 0 else {
            throw processError(code: "ADB_LOCATION_FAILED", stderr: out.stderr, fallback: "Failed to set Android location.")
        }
    }

    static func clearLocation(udid: String) async throws {
        // Android emulator does not provide a native clear geo fix command;
        // callers simply reset the UI selector to "None".
    }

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
        let userApps = userResult.status == 0
            ? parsePackagesOutput(String(decoding: userResult.stdout, as: UTF8.self), isSystem: false)
            : []
        let sysApps = sysResult.status == 0
            ? parsePackagesOutput(String(decoding: sysResult.stdout, as: UTF8.self), isSystem: true)
            : []
        return userApps + sysApps
    }

    static func installAndLaunch(udid: String, apkPath: String, packageName: String?) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let apkURL = URL(fileURLWithPath: apkPath).standardizedFileURL
        guard apkURL.pathExtension.lowercased() == "apk",
            FileManager.default.fileExists(atPath: apkURL.path)
        else {
            throw CortaIPCError(code: "INVALID_APP", message: "APK file does not exist or is not an .apk: \(apkURL.path)")
        }

        let install = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "install", "-r", apkURL.path],
            environment: sdk.environment,
            timeoutSeconds: 90)
        guard install.status == 0 else {
            throw processError(code: "ADB_INSTALL_FAILED", stderr: install.stderr, fallback: "Failed to install \(apkURL.lastPathComponent).")
        }

        var resolvedPackage = packageName.flatMap { $0.isEmpty ? nil : $0 }
        var resolvedActivity: String?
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
            resolvedActivity = parsed.launchableActivity
        }

        guard let pkg = resolvedPackage else {
            return apkURL.deletingPathExtension().lastPathComponent
        }
        try requireAndroidName(pkg)
        if let activity = resolvedActivity, isValidAndroidName(activity) {
            _ = try? await runProcess(
                executable: sdk.adbPath,
                arguments: ["-s", serial, "shell", "am", "start", "-n", "'\(pkg)/\(activity)'"],
                environment: sdk.environment,
                timeoutSeconds: 15)
        } else {
            try await launchApp(udid: udid, bundleId: pkg)
        }
        return pkg
    }

    private static func requireAndroidName(_ name: String) throws {
        guard isValidAndroidName(name) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "Not an Android package name: \(name)")
        }
    }

    static func launchApp(udid: String, bundleId: String) async throws {
        try requireAndroidName(bundleId)
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "monkey", "-p", bundleId, "-c", "android.intent.category.LAUNCHER", "1"],
            environment: sdk.environment,
            timeoutSeconds: 15)
        guard out.status == 0 else {
            throw processError(code: "ADB_LAUNCH_FAILED", stderr: out.stderr, fallback: "Failed to launch \(bundleId).")
        }
    }

    static func uninstallApp(udid: String, bundleId: String) async throws {
        try requireAndroidName(bundleId)
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "uninstall", bundleId],
            environment: sdk.environment,
            timeoutSeconds: 20)
        guard out.status == 0 else {
            throw processError(code: "ADB_UNINSTALL_FAILED", stderr: out.stderr, fallback: "Failed to uninstall \(bundleId).")
        }
    }

    /// Paths whose changes mean Android Studio added, renamed, deleted, or
    /// reconfigured an AVD, or installed a new official skin.
    ///
    /// Watching only the AVD root misses edits inside `Name.avd/config.ini`,
    /// which is where Studio stores the display name and the device skin.
    static func studioSyncWatchURLs(
        avdRoot: URL?,
        skinRoots: [URL],
        fileManager: FileManager = .default
    ) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { return }
            urls.append(URL(fileURLWithPath: path))
        }
        func addExistingOrAncestor(_ url: URL) {
            if fileManager.fileExists(atPath: url.path) {
                add(url)
                return
            }
            var ancestor = url.deletingLastPathComponent()
            while ancestor.pathComponents.count > 1, !fileManager.fileExists(atPath: ancestor.path) {
                ancestor = ancestor.deletingLastPathComponent()
            }
            if fileManager.fileExists(atPath: ancestor.path) { add(ancestor) }
        }

        if let avdRoot {
            addExistingOrAncestor(avdRoot)
            if let entries = try? fileManager.contentsOfDirectory(
                at: avdRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            {
                for entry in entries {
                    if entry.pathExtension == "ini" {
                        add(entry)
                        if let text = try? String(contentsOf: entry, encoding: .utf8),
                            let explicit = parseIniProperties(text)["path"], !explicit.isEmpty
                        {
                            let avdDir = URL(fileURLWithPath: explicit, isDirectory: true)
                            addExistingOrAncestor(avdDir)
                            let config = avdDir.appendingPathComponent("config.ini")
                            if fileManager.fileExists(atPath: config.path) { add(config) }
                        }
                    } else if entry.lastPathComponent.hasSuffix(".avd") {
                        add(entry)
                        let config = entry.appendingPathComponent("config.ini")
                        if fileManager.fileExists(atPath: config.path) { add(config) }
                    }
                }
            }
        }
        for root in skinRoots {
            addExistingOrAncestor(root)
        }
        return urls
    }

    /// Watches Android Studio's AVD files and official skin folders. The
    /// returned watcher re-arms itself after each change, including atomic
    /// replacements of `config.ini`.
    static func startStudioSyncWatcher(
        onChange: @escaping @Sendable () -> Void
    ) -> AndroidStudioSyncWatcher {
        let watcher = AndroidStudioSyncWatcher(onChange: onChange)
        watcher.start()
        return watcher
    }

    // MARK: - Helpers

    private static func runADBSetting(udid: String, shellArgs: [String], fallbackError: String) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid)
        else {
            throw CortaIPCError(code: "NO_BOOTED_DEVICE", message: "Android emulator is not running.")
        }
        let out = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell"] + shellArgs,
            environment: sdk.environment,
            timeoutSeconds: 8)
        guard out.status == 0 else {
            throw processError(code: "ADB_SETTING_FAILED", stderr: out.stderr, fallback: fallbackError)
        }
    }

    private static func abi(forAVD name: String, sdk: AndroidSDKPaths) -> String? {
        let iniURL = sdk.avdRootDirectory.appendingPathComponent("\(name).ini")
        let iniProps = (try? String(contentsOf: iniURL, encoding: .utf8)).map(parseIniProperties) ?? [:]
        let avdDir: URL
        if let explicitPath = iniProps["path"], !explicitPath.isEmpty {
            avdDir = URL(fileURLWithPath: explicitPath, isDirectory: true)
        } else {
            avdDir = sdk.avdRootDirectory.appendingPathComponent("\(name).avd", isDirectory: true)
        }
        let config = (try? String(
            contentsOf: avdDir.appendingPathComponent("config.ini"), encoding: .utf8))
            .map(parseIniProperties) ?? [:]
        return config["abi.type"].flatMap { $0.isEmpty ? nil : $0 }
            ?? config["image.sysdir.1"].flatMap(abi(fromSysdir:))
    }

    private static func abi(fromSysdir sysdir: String) -> String? {
        sysdir.split(separator: "/").map(String.init).last { $0.contains("arm") || $0.contains("x86") }
    }

    private static func extractAPILevel(fromSysdir sysdir: String) -> String? {
        for component in sysdir.split(separator: "/") {
            if component.hasPrefix("android-") {
                return String(component.dropFirst("android-".count))
            }
        }
        return nil
    }

    private static func uniqueDesktopURL(extension ext: String) -> URL {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = "Corta-Android-\(formatter.string(from: Date()))"
        var destinationURL = desktop.appendingPathComponent("\(stem).\(ext)")
        var counter = 1
        while FileManager.default.fileExists(atPath: destinationURL.path) {
            destinationURL = desktop.appendingPathComponent("\(stem)-\(counter).\(ext)")
            counter += 1
        }
        return destinationURL
    }

    private static func imageDimensions(at url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (width, height)
    }

    private static func processError(code: String, stderr: Data, fallback: String) -> CortaIPCError {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CortaIPCError(code: code, message: text.isEmpty ? fallback : String(text.prefix(500)))
    }

    struct CommandOutput: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: Double
    ) async throws -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw CortaIPCError(code: "EXECUTABLE_MISSING", message: "Executable not found: \(executable)")
        }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = environment
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let group = DispatchGroup()
            let buffer = Mutex<(stdout: Data, stderr: Data)>((Data(), Data()))

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                buffer.withLock { $0.stdout = data }
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                buffer.withLock { $0.stderr = data }
                group.leave()
            }

            do {
                try process.run()
            } catch {
                stdoutPipe.fileHandleForReading.closeFile()
                stderrPipe.fileHandleForReading.closeFile()
                throw CortaIPCError(code: "EXEC_FAILED", message: error.localizedDescription)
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
                throw CortaIPCError(code: "ADB_TIMEOUT", message: "Command timed out after \(Int(timeoutSeconds))s.")
            }

            process.waitUntilExit()
            await withCheckedContinuation { continuation in
                group.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }
            let captured = buffer.withLock { $0 }
            return CommandOutput(status: process.terminationStatus, stdout: captured.stdout, stderr: captured.stderr)
        }.value
    }
}

// MARK: - Android Video Recorder (Zero Residue)

/// Records an Android emulator screen via `screenrecord`, pulls the finalized
/// `.mp4` to the user's Desktop, and deletes the temporary `/sdcard` file.
nonisolated final class AndroidVideoRecorder: @unchecked Sendable {
    let outputURL: URL
    private let sdk: AndroidSDKPaths
    private let serial: String
    private let remotePath: String
    private let process: Process
    private let lock = NSLock()
    private var didStop = false

    init(sdk: AndroidSDKPaths, serial: String, remotePath: String, outputURL: URL, process: Process) {
        self.sdk = sdk
        self.serial = serial
        self.remotePath = remotePath
        self.outputURL = outputURL
        self.process = process
    }

    func stop() async -> URL {
        let shouldStop = lock.withLock { () -> Bool in
            guard !didStop else { return false }
            didStop = true
            return true
        }
        guard shouldStop else { return outputURL }

        _ = try? await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "pkill", "-2", "screenrecord"],
            environment: sdk.environment,
            timeoutSeconds: 5)
        if process.isRunning {
            process.terminate()
        }
        try? await Task.sleep(for: .milliseconds(800))

        _ = try? await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "pull", remotePath, outputURL.path],
            environment: sdk.environment,
            timeoutSeconds: 30)
        // Zero residue on device.
        _ = try? await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath,
            arguments: ["-s", serial, "shell", "rm", "-f", remotePath],
            environment: sdk.environment,
            timeoutSeconds: 5)
        return outputURL
    }
}

/// Live watch of the AVD directory, each AVD `config.ini`, and official skin
/// folders. Mirrors the iOS `SimDeviceSet` observer: a change notifies Corta,
/// which re-lists devices and re-resolves the shell.
nonisolated final class AndroidStudioSyncWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.noahqin.Corta.android-studio-sync", qos: .utility)
    private let onChange: @Sendable () -> Void
    private let avdRootOverride: URL?
    private let skinRootsOverride: [URL]?
    private var sources: [DispatchSourceFileSystemObject] = []
    private var cancelled = false

    init(
        avdRoot: URL? = nil,
        skinRoots: [URL]? = nil,
        onChange: @escaping @Sendable () -> Void
    ) {
        self.avdRootOverride = avdRoot
        self.skinRootsOverride = skinRoots
        self.onChange = onChange
    }

    func start() {
        queue.sync { rearmOnQueue() }
    }

    func rearm() {
        queue.async { [weak self] in self?.rearmOnQueue() }
    }

    func cancel() {
        queue.sync {
            cancelled = true
            cancelSources()
        }
    }

    private func rearmOnQueue() {
        guard !cancelled else { return }
        cancelSources()
        let sdk = AndroidSDKLocator.locate()
        let urls = AndroidEmulatorManager.studioSyncWatchURLs(
            avdRoot: avdRootOverride ?? sdk?.avdRootDirectory,
            skinRoots: skinRootsOverride ?? [])
        for url in urls {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib, .link, .revoke],
                queue: queue)
            source.setEventHandler { [weak self] in
                guard let self, !self.cancelled else { return }
                self.onChange()
                self.rearmOnQueue()
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources.append(source)
        }
    }

    private func cancelSources() {
        for source in sources { source.cancel() }
        sources.removeAll(keepingCapacity: true)
    }
}
