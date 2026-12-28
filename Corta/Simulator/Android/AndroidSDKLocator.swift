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

import Foundation

/// Describes an installed Android system image discovered inside `$ANDROID_HOME/system-images`.
nonisolated struct AndroidSystemImage: Sendable, Hashable, Identifiable {
    let apiLevel: String
    let tag: String
    let abi: String
    let relativeSysdir: String

    var id: String { relativeSysdir }

    private var tagLabel: String {
        switch tag {
        case "google_apis_playstore": "Google Play"
        case "google_apis": "Google APIs"
        case "default": "AOSP"
        default: tag.replacingOccurrences(of: "_", with: " ")
        }
    }

    var displayName: String { "Android \(apiLevel) (\(tagLabel), \(abi))" }

    /// The closed picker truncates the tail. Keep the API and ABI before vendor names.
    var pickerTitle: String {
        "API \(apiLevel) · \(abi) · \(tagLabel)"
    }
}

/// Resolved paths and environment variables for the local Android SDK.
nonisolated struct AndroidSDKPaths: Sendable, Equatable {
    let sdkRoot: URL
    let adbPath: String
    let emulatorPath: String
    let aapt2Path: String?
    let avdRootDirectory: URL

    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_HOME"] = sdkRoot.path
        env["ANDROID_SDK_ROOT"] = sdkRoot.path
        env["ANDROID_AVD_HOME"] = avdRootDirectory.path
        return env
    }
}

/// Zero-dependency discovery helper for Android SDK tools (`adb`, `emulator`,
/// `aapt2`), AVD storage, and installed system images.
nonisolated enum AndroidSDKLocator {
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> AndroidSDKPaths? {
        let fileManager = FileManager.default
        var candidates: [URL] = []
        if let envHome = environment["ANDROID_HOME"], !envHome.isEmpty {
            candidates.append(URL(fileURLWithPath: envHome, isDirectory: true))
        }
        if let envRoot = environment["ANDROID_SDK_ROOT"], !envRoot.isEmpty {
            candidates.append(URL(fileURLWithPath: envRoot, isDirectory: true))
        }
        candidates.append(homeDirectory.appendingPathComponent("Library/Android/sdk", isDirectory: true))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/share/android-commandlinetools", isDirectory: true))
        candidates.append(homeDirectory.appendingPathComponent("Android/Sdk", isDirectory: true))

        var seen = Set<String>()
        for candidate in candidates {
            let path = candidate.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            let adbPath = candidate.appendingPathComponent("platform-tools/adb").path
            let emulatorPath = candidate.appendingPathComponent("emulator/emulator").path
            guard fileManager.isExecutableFile(atPath: adbPath),
                fileManager.isExecutableFile(atPath: emulatorPath)
            else { continue }

            let avdRoot: URL
            if let envAVD = environment["ANDROID_AVD_HOME"], !envAVD.isEmpty {
                avdRoot = URL(fileURLWithPath: envAVD, isDirectory: true)
            } else {
                avdRoot = homeDirectory.appendingPathComponent(".android/avd", isDirectory: true)
            }
            let aapt2Path = locateAAPT2(in: candidate)
            return AndroidSDKPaths(
                sdkRoot: candidate,
                adbPath: adbPath,
                emulatorPath: emulatorPath,
                aapt2Path: aapt2Path,
                avdRootDirectory: avdRoot)
        }
        return nil
    }

    static func installedSystemImages(in sdkRoot: URL) throws -> [AndroidSystemImage] {
        let fileManager = FileManager.default
        let imagesRoot = sdkRoot.appendingPathComponent("system-images", isDirectory: true)
        let apiDirs: [URL]
        do {
            guard try imagesRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            apiDirs = try fileManager.contentsOfDirectory(
                at: imagesRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            // A fresh SDK need not contain a system-images directory yet.
            return []
        }

        var results: [AndroidSystemImage] = []
        for apiDir in apiDirs {
            let apiName = apiDir.lastPathComponent
            guard apiName.hasPrefix("android-"),
                try apiDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            else { continue }
            let apiLevel = String(apiName.dropFirst("android-".count))
            let tagDirs = try fileManager.contentsOfDirectory(
                at: apiDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            for tagDir in tagDirs {
                guard try tagDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                results += try images(in: tagDir, apiLevel: apiLevel)
            }
        }

        results.removeAll { !AndroidEmulatorManager.isHardwareAcceleratedABI($0.abi) }

        return results.sorted { lhs, rhs in
            let apiOrder = compareVersions(lhs.apiLevel, rhs.apiLevel)
            if apiOrder != .orderedSame { return apiOrder == .orderedDescending }
            let lhsArm = lhs.abi.hasPrefix("arm64")
            let rhsArm = rhs.abi.hasPrefix("arm64")
            if lhsArm != rhsArm { return lhsArm }
            if lhs.tag != rhs.tag {
                let lhsPlay = lhs.tag.contains("playstore")
                let rhsPlay = rhs.tag.contains("playstore")
                if lhsPlay != rhsPlay { return lhsPlay }
                return lhs.tag < rhs.tag
            }
            return lhs.abi < rhs.abi
        }
    }

    private static func images(in tagDir: URL, apiLevel: String) throws -> [AndroidSystemImage] {
        let fileManager = FileManager.default
        var results: [AndroidSystemImage] = []
        let tag = tagDir.lastPathComponent
        let abiDirs = try fileManager.contentsOfDirectory(
            at: tagDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        for abiDir in abiDirs {
            let abi = abiDir.lastPathComponent
            let hasSystemImage = fileManager.fileExists(atPath: abiDir
                .appendingPathComponent("system.img").path)
            let hasSourceProps = fileManager.fileExists(atPath: abiDir
                .appendingPathComponent("source.properties").path)
            guard hasSystemImage || hasSourceProps else { continue }
            let relative = "system-images/android-\(apiLevel)/\(tag)/\(abi)/"
            results.append(AndroidSystemImage(
                apiLevel: apiLevel,
                tag: tag,
                abi: abi,
                relativeSysdir: relative))
        }
        return results
    }

    private static func locateAAPT2(in sdkRoot: URL) -> String? {
        let fileManager = FileManager.default
        let buildToolsRoot = sdkRoot.appendingPathComponent("build-tools", isDirectory: true)
        guard let versions = try? fileManager.contentsOfDirectory(
            at: buildToolsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return nil }
        let sorted = versions.sorted { compareVersions($0.lastPathComponent,
            $1.lastPathComponent) == .orderedDescending }
        for versionDir in sorted {
            let candidate = versionDir.appendingPathComponent("aapt2").path
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsParts = lhs.split(separator: ".").compactMap { Int($0) }
        let rhsParts = rhs.split(separator: ".").compactMap { Int($0) }
        let count = max(lhsParts.count, rhsParts.count)
        for index in 0..<count {
            let a = index < lhsParts.count ? lhsParts[index] : 0
            let b = index < rhsParts.count ? rhsParts[index] : 0
            if a != b { return a < b ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}
