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

import CortaIPC
import Darwin
import Foundation

nonisolated extension AndroidEmulatorManager {
    static var unconfirmedShutdown: CortaIPCError {
        CortaIPCError(code: "SHUTDOWN_FAILED", message: "Android shutdown could not be confirmed.")
    }

    // Discovery tolerates offline entries and caches serials. Neither is
    // evidence that it is safe to modify a disk image.
    static func confirmedSerial(
        named name: String, listing: String, identify: @Sendable (String) async throws -> String
    ) async throws -> String? {
        let lines = listing.split(whereSeparator: \.isNewline)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "List of devices attached" else {
            throw unconfirmedShutdown
        }
        var match: String?
        for line in lines.dropFirst() {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { throw unconfirmedShutdown }
            let serial = String(fields[0])
            guard serial.hasPrefix("emulator-") else { continue }
            guard fields[1] == "device" else { throw unconfirmedShutdown }
            let actual = try await identify(serial)
            guard !actual.isEmpty, actual != "OK", !actual.hasPrefix("KO:") else { throw unconfirmedShutdown }
            if actual == name {
                guard match == nil else { throw unconfirmedShutdown }
                match = serial
            }
        }
        return match
    }

    static func liveSerial(named name: String, sdk: AndroidSDKPaths) async throws -> String? {
        let output = try await runProcess(executable: sdk.adbPath, arguments: ["devices"],
                                          environment: sdk.environment, timeoutSeconds: 6)
        guard output.status == 0, let listing = String(data: output.stdout, encoding: .utf8) else {
            throw unconfirmedShutdown
        }
        return try await confirmedSerial(named: name, listing: listing) { serial in
            let result = try await runProcess(
                executable: sdk.adbPath, arguments: ["-s", serial, "emu", "avd", "name"],
                environment: sdk.environment, timeoutSeconds: 4)
            guard result.status == 0, let text = String(data: result.stdout, encoding: .utf8),
                let first = text.split(whereSeparator: \.isNewline).first else { throw unconfirmedShutdown }
            return first.trimmingCharacters(in: .whitespaces)
        }
    }

    static func waitForShutdown(
        of serial: String, launch: SimulatorLifecycleTracker.AndroidLaunch? = nil,
        timeout: Duration = .seconds(8), probe: @Sendable () async throws -> String?
    ) async throws {
        let deadline = SuspendingClock.now + timeout
        repeat {
            try Task.checkCancellation()
            do {
                let current = try await probe()
                try Task.checkCancellation()
                if let current {
                    guard current == serial else {
                        throw CortaIPCError(code: "DEVICE_CHANGED", message: "Emulator changed during shutdown.")
                    }
                } else if launch?.process.isRunning != true {
                    return
                }
            } catch let error as CortaIPCError where error == unconfirmedShutdown {
                // After a successful kill the console can disappear before adb drops its entry.
                // Retry only the read. An incomplete listing never confirms shutdown.
            }
            let remaining = deadline - SuspendingClock.now
            guard remaining > .zero else { throw unconfirmedShutdown }
            try await Task.sleep(for: min(.milliseconds(300), remaining))
        } while SuspendingClock.now < deadline
        throw unconfirmedShutdown
    }

    struct DiskTarget: Equatable, Sendable {
        let directory: URL
        let index: URL
        let indexText: String
        let indexID: ino_t
        let directoryID: ino_t
        let volume: dev_t

        static func read(name: String, root: URL) throws -> Self {
            let index = root.appendingPathComponent(name + ".ini")
            var info = stat()
            guard lstat(index.path, &info) == 0 else {
                throw CortaIPCError(code: "DEVICE_NOT_FOUND", message: "Could not locate AVD index.")
            }
            guard info.st_mode & S_IFMT == S_IFREG,
                let text = try? String(contentsOf: index, encoding: .utf8),
                let path = AndroidEmulatorManager.parseIniProperties(text)["path"], path.hasPrefix("/")
            else { throw changed }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            let expected = root.appendingPathComponent(name + ".avd", isDirectory: true)
            // Never extend recursive removal to an arbitrary external directory.
            guard directory.path.utf8.elementsEqual(expected.path.utf8) else { throw changed }
            var folder = stat()
            let config = directory.appendingPathComponent("config.ini")
            var file = stat()
            guard lstat(directory.path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR,
                lstat(config.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
                let contents = try? String(contentsOf: config, encoding: .utf8),
                AndroidEmulatorManager.parseIniProperties(contents)["AvdId"] == name else { throw changed }
            return Self(directory: directory, index: index, indexText: text, indexID: info.st_ino,
                        directoryID: folder.st_ino, volume: folder.st_dev)
        }

        static var changed: CortaIPCError {
            CortaIPCError(code: "DEVICE_CHANGED", message: "Could not verify the Android AVD directory.")
        }
    }

    static func stoppedTarget(udid: String, rootOverride: URL?) async throws -> DiskTarget {
        if let rootOverride {
            return try await stoppedTarget(udid: udid, root: rootOverride) { _ in }
        }
        guard let sdk = AndroidSDKLocator.locate() else { throw unconfirmedShutdown }
        return try await stoppedTarget(udid: udid, root: sdk.avdRootDirectory) { try await shutdown(udid: $0) }
    }

    static func stoppedTarget(
        udid: String, root: URL, stop: @Sendable (String) async throws -> Void
    ) async throws -> DiskTarget {
        guard let name = avdName(from: udid) else { throw DiskTarget.changed }
        let before = try DiskTarget.read(name: name, root: root)
        try await stop(udid)
        try Task.checkCancellation()
        guard try DiskTarget.read(name: name, root: root) == before else { throw DiskTarget.changed }
        // ADB may disconnect before the emulator has released the disk.
        var info = stat()
        let lock = before.directory.appendingPathComponent("hardware-qemu.ini.lock")
        guard lstat(lock.path, &info) != 0, errno == ENOENT else { throw unconfirmedShutdown }
        return before
    }
}
