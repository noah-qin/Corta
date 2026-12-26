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

import Darwin
import Foundation

/// The gRPC control endpoint a running emulator advertises.
nonisolated struct AndroidEmulatorEndpoint: Sendable, Equatable {
    let port: UInt16
    /// Directory the emulator watches for client public keys.
    let jwksDirectory: URL
    /// File that lists the keys the emulator currently accepts.
    let activeJWK: URL
}

/// Reads the `pid_<pid>.ini` files a running emulator writes for Android
/// Studio, which carry its gRPC port and the key directory used to sign
/// requests. The static `grpc.token` in that file is not accepted.
nonisolated enum AndroidEmulatorDiscovery {
    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/TemporaryItems/avd/running", isDirectory: true)
    }

    static func endpoint(
        forSerial serial: String,
        directory: URL = defaultDirectory,
        isProcessAlive: (pid_t) -> Bool = { Darwin.kill($0, 0) == 0 }
    ) -> AndroidEmulatorEndpoint? {
        guard serial.hasPrefix("emulator-"),
            let consolePort = UInt16(serial.dropFirst("emulator-".count)),
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return nil }
        for url in entries where url.pathExtension == "ini" {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("pid_"), let pid = pid_t(name.dropFirst("pid_".count)),
                isProcessAlive(pid), isOwnedByCurrentUser(url),
                let text = try? String(contentsOf: url, encoding: .utf8)
            else { continue }
            let properties = AndroidEmulatorManager.parseIniProperties(text)
            guard properties["port.serial"].flatMap(UInt16.init) == consolePort,
                let port = properties["grpc.port"].flatMap(UInt16.init),
                let jwks = properties["grpc.jwks"], jwks.hasPrefix("/"),
                let active = properties["grpc.jwk_active"], active.hasPrefix("/")
            else { continue }
            let jwksDirectory = URL(fileURLWithPath: jwks, isDirectory: true)
            let activeJWK = URL(fileURLWithPath: active)
            guard isOwnedByCurrentUser(directory: jwksDirectory),
                activeJWK.deletingLastPathComponent().standardizedFileURL
                    == jwksDirectory.standardizedFileURL
            else { continue }
            return AndroidEmulatorEndpoint(
                port: port, jwksDirectory: jwksDirectory, activeJWK: activeJWK)
        }
        return nil
    }

    private static func isOwnedByCurrentUser(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return info.st_uid == getuid()
    }

    private static func isOwnedByCurrentUser(directory url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        return info.st_uid == getuid()
    }
}
