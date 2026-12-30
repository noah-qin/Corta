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
    // MARK: - Helpers

    static func runADBSetting(
        udid: String, expectedSerial: String? = nil, shellArgs: [String], fallbackError: String
    ) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
            let serial = await resolvedSerial(for: udid), expectedSerial == nil || serial == expectedSerial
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

    static func abi(forAVD name: String, sdk: AndroidSDKPaths) -> String? {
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

    static func abi(fromSysdir sysdir: String) -> String? {
        sysdir.split(separator: "/").map(String.init).last { $0.contains("arm") || $0.contains("x86") }
    }

    static func extractAPILevel(fromSysdir sysdir: String) -> String? {
        for component in sysdir.split(separator: "/") where component.hasPrefix("android-") {
            return String(component.dropFirst("android-".count))
        }
        return nil
    }

    static func uniqueDesktopURL(extension ext: String) -> URL {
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

    static func processError(code: String, stderr: Data, fallback: String) -> CortaIPCError {
        let text = String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return CortaIPCError(code: code, message: text.isEmpty ? fallback : String(text.prefix(500)))
    }

    typealias CommandOutput = SimulatorCommand.Output

    static func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: Double
    ) async throws -> CommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw CortaIPCError(code: "EXECUTABLE_MISSING", message: "Executable not found: \(executable)")
        }
        return try await SimulatorCommand.run(
            executable, arguments, environment: environment, timeout: timeoutSeconds, timeoutCode: "ADB_TIMEOUT")
    }
}

/// Live watch of the AVD directory, each AVD `config.ini`, and official skin
/// folders. Mirrors the iOS `SimDeviceSet` observer: a change notifies Corta,
/// which re-lists devices and re-resolves the shell.
nonisolated final class AndroidStudioSyncWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.noahqin.Corta.android-studio-sync", qos: .utility)
    let onChange: @Sendable () -> Void
    let avdRootOverride: URL?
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
