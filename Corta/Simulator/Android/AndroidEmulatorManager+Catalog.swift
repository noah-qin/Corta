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
    static func createAVD(
        name: String,
        preset: AndroidDevicePreset,
        systemImage: AndroidSystemImage,
        avdRootOverride: URL? = nil
    ) async throws -> String {
        let trimmed = String(String.UnicodeScalarView(
            name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0)
                && !CharacterSet.newlines.contains($0) }))
            .trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "AVD name cannot be empty.")
        }
        guard isHardwareAcceleratedABI(systemImage.abi) else {
            throw CortaIPCError(
                code: "ANDROID_IMAGE_UNSUPPORTED",
                message: "Corta creates Android devices only from \(preferredABI) system images,"
                        + " which can run with hardware acceleration.")
        }
        let avdRoot: URL
        if let avdRootOverride {
            avdRoot = avdRootOverride
        } else if let sdk = AndroidSDKLocator.locate() {
            avdRoot = sdk.avdRootDirectory
        } else {
            throw CortaIPCError(code: "ANDROID_SDK_MISSING", message: "Android SDK was not found.")
        }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: avdRoot, withIntermediateDirectories: true)

        let baseID = sanitizeAVDIdentifier(trimmed)
        var avdID = baseID
        var suffix = 2
        while fileManager.fileExists(atPath: avdRoot.appendingPathComponent("\(avdID).ini").path)
            || fileManager.fileExists(atPath: avdRoot.appendingPathComponent("\(avdID).avd").path)
        {
            avdID = "\(baseID)_\(suffix)"
            suffix += 1
        }

        let avdDir = avdRoot.appendingPathComponent("\(avdID).avd", isDirectory: true)
        try fileManager.createDirectory(at: avdDir, withIntermediateDirectories: true)

        let configINI = configText(avdID, displayName: trimmed, preset: preset, systemImage: systemImage)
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

    private static func configText(
        _ avdID: String, displayName: String, preset: AndroidDevicePreset, systemImage: AndroidSystemImage
    ) -> String {
        let cpuArch = systemImage.abi.hasPrefix("arm64") ? "arm64" : "x86_64"
        let playStore = systemImage.tag.contains("playstore") ? "true" : "false"
        let sysdir = systemImage.relativeSysdir.hasSuffix("/")
            ? systemImage.relativeSysdir
            : systemImage.relativeSysdir + "/"

        return """
            AvdId=\(avdID)
            PlayStore.enabled=\(playStore)
            abi.type=\(systemImage.abi)
            avd.ini.displayname=\(displayName)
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
        let fileManager = FileManager.default
        let iniURL = avdRoot.appendingPathComponent("\(avdName).ini")
        let avdDir = avdRoot.appendingPathComponent("\(avdName).avd", isDirectory: true)
        if fileManager.fileExists(atPath: avdDir.path) {
            try fileManager.removeItem(at: avdDir)
        }
        if fileManager.fileExists(atPath: iniURL.path) {
            try fileManager.removeItem(at: iniURL)
        }
        metadataByAVDCache.withLock { _ = $0.removeValue(forKey: avdName) }
        serialByAVDCache.withLock { _ = $0.removeValue(forKey: avdName) }
        cacheDisplayCornerRadii(nil, for: udid)
    }
}
