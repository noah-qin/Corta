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
    // MARK: - Device discovery & lifecycle

    static func listDevices() async -> [CortaIPCDevice] {
        guard let sdk = AndroidSDKLocator.locate() else { return [] }
        return (try? await listDevices(sdk, strict: false)) ?? []
    }

    /// Only the sidebar needs authoritative presence and boot state. Other
    /// consumers retain the best-effort list during ADB outages.
    static func deviceInventory() async -> SimulatorDeviceInventory.Listing? {
        guard let sdk = AndroidSDKLocator.locate() else { return nil }
        do {
            return .success(try await listDevices(sdk, strict: true))
        } catch {
            return .failure(error)
        }
    }

    private static func listDevices(_ sdk: AndroidSDKPaths, strict: Bool) async throws -> [CortaIPCDevice] {
        let metadataList = try readCatalog(sdk, strict: strict)
        let serialMap: [String: String]
        if strict {
            serialMap = metadataList.isEmpty ? [:] : try await onlineDevices(sdk, strict: true)
        } else {
            serialMap = (try? await onlineDevices(sdk, strict: false)) ?? [:]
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

    private static func readCatalog(_ sdk: AndroidSDKPaths, strict: Bool) throws -> [AndroidAVDMetadata] {
        var metadataList: [AndroidAVDMetadata] = []
        if let entries = try catalogEntries(sdk, strict: strict) {
            for entry in entries where entry.pathExtension == "ini" {
                let avdName = entry.deletingPathExtension().lastPathComponent
                guard !avdName.isEmpty,
                    let iniText = try readEntry(entry, strict: strict)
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
                let apiLevel = apiLevel(ini: iniProps, config: configProps)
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
                    lcdWidth: Int(configProps["hw.lcd.width"] ?? "") ?? 1080,
                    lcdHeight: Int(configProps["hw.lcd.height"] ?? "") ?? 2400,
                    lcdDensity: Int(configProps["hw.lcd.density"] ?? "") ?? 420,
                    skinName: skinName,
                    skinPath: skinPath,
                    deviceName: deviceName,
                    abi: abi,
                    hasCoverDisplay: (Int(configProps["hw.displayRegion.0.1.width"] ?? "") ?? 0) > 0,
                    hasHinge: ["yes", "true", "1"].contains(configProps["hw.sensor.hinge"]?.lowercased() ?? ""),
                    modeSizes: AndroidAVDMetadata.resizableSizes(configProps["hw.resizable.configs"])))
            }
        }
        return metadataList
    }

    private static func catalogEntries(_ sdk: AndroidSDKPaths, strict: Bool) throws -> [URL]? {
        do {
            return try FileManager.default.contentsOfDirectory(
                at: sdk.avdRootDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            if strict { throw error }
            return nil
        }
    }

    private static func readEntry(_ entry: URL, strict: Bool) throws -> String? {
        if strict { return try String(contentsOf: entry, encoding: .utf8) }
        return try? String(contentsOf: entry, encoding: .utf8)
    }

    private static func apiLevel(ini iniProps: [String: String], config configProps: [String: String]) -> String {
        let targetRaw = iniProps["target"] ?? ""
        return targetRaw.hasPrefix("android-")
            ? String(targetRaw.dropFirst("android-".count))
            : (configProps["image.sysdir.1"].flatMap(extractAPILevel(fromSysdir:)) ?? "?")
    }

    private static func onlineDevices(_ sdk: AndroidSDKPaths, strict: Bool) async throws -> [String: String] {
        var serialMap: [String: String] = [:]
        let output = try await runProcess(
            executable: sdk.adbPath,
            arguments: ["devices"],
            environment: sdk.environment,
            timeoutSeconds: 6)
        guard output.status == 0 else {
            throw processError(code: "ADB_LIST_FAILED", stderr: output.stderr, fallback: "adb devices failed.")
        }
        let online = parseADBDevicesOutput(String(decoding: output.stdout, as: UTF8.self))
        for entry in online where entry.state == "device" {
            do {
                let name = try await runningAVDName(entry.serial, sdk: sdk)
                serialMap[name] = entry.serial
            } catch {
                if strict { throw error }
            }
        }
        return serialMap
    }

    static func runningAVDName(_ serial: String) async throws -> String {
        guard let sdk = AndroidSDKLocator.locate() else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK unavailable.")
        }
        return try await runningAVDName(serial, sdk: sdk)
    }

    private static func runningAVDName(_ serial: String, sdk: AndroidSDKPaths) async throws -> String {
        let output = try await runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "emu", "avd", "name"],
            environment: sdk.environment, timeoutSeconds: 4)
        let text = String(decoding: output.stdout, as: UTF8.self)
        guard output.status == 0, let name = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty && $0 != "OK" }) else {
            throw processError(code: "ADB_NAME_FAILED", stderr: output.stderr, fallback: "adb emu avd name failed.")
        }
        return name
    }

    static func resolvedSerial(for udid: String) async -> String? {
        guard let targetName = avdName(from: udid) else { return nil }
        if let cached = serialByAVDCache.withLock({ $0[targetName] }) {
            return cached
        }
        _ = await listDevices()
        return serialByAVDCache.withLock { $0[targetName] }
    }
}
