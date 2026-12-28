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
    /// Parses `xcrun simctl list devices available -j` output, keeping only
    /// available iOS runtimes sorted by Booted first, runtime descending, then name.
    static func parseDevicesJSON(_ data: Data) throws -> [CortaIPCDevice] {
        struct Payload: Decodable {
            struct RawDevice: Decodable {
                let udid: String
                let name: String
                let state: String
                let isAvailable: Bool?
                let deviceTypeIdentifier: String?
            }
            let devices: [String: [RawDevice]]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse simulator list from xcrun simctl.")
        }

        var typeMap: [String: String] = [:]
        var result: [CortaIPCDevice] = []
        for (runtimeKey, rawDevices) in payload.devices {
            guard runtimeKey.hasPrefix(iosRuntimePrefix) else { continue }
            let runtime = formatRuntime(runtimeKey)
            for raw in rawDevices where raw.isAvailable ?? true {
                if let typeID = raw.deviceTypeIdentifier, !typeID.isEmpty {
                    typeMap[raw.udid.uppercased()] = typeID
                }
                result.append(CortaIPCDevice(
                    udid: raw.udid,
                    name: raw.name,
                    runtime: runtime,
                    state: raw.state,
                    platform: "ios"))
            }
        }
        if !typeMap.isEmpty {
            deviceTypeByUDIDCache.withLock { cache in
                for (key, value) in typeMap { cache[key] = value }
            }
        }

        return result.sorted { lhs, rhs in
            let lhsBooted = lhs.state == "Booted"
            let rhsBooted = rhs.state == "Booted"
            if lhsBooted != rhsBooted { return lhsBooted }
            let runtimeOrder = compareRuntimeVersions(lhs.runtime, rhs.runtime)
            if runtimeOrder != .orderedSame { return runtimeOrder == .orderedDescending }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return lhs.udid < rhs.udid
        }
    }

    /// Parses `xcrun simctl list devicetypes -j`, keeping iPhone and iPad types
    /// and caching their `.simdevicetype` bundle paths for chrome resolution.
    static func parseDeviceTypesJSON(_ data: Data) throws -> [SimulatorDeviceType] {
        struct Payload: Decodable {
            struct RawType: Decodable {
                let identifier: String
                let name: String
                let productFamily: String?
                let bundlePath: String?
            }
            let devicetypes: [RawType]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse device types from xcrun simctl.")
        }

        var pathMap: [String: String] = [:]
        var result: [SimulatorDeviceType] = []
        for raw in payload.devicetypes {
            let family = raw.productFamily ?? ""
            guard family == "iPhone" || family == "iPad" else { continue }
            if let path = raw.bundlePath, !path.isEmpty {
                pathMap[raw.identifier] = path
            }
            result.append(SimulatorDeviceType(
                identifier: raw.identifier,
                name: raw.name,
                productFamily: family,
                bundlePath: raw.bundlePath))
        }
        if !pathMap.isEmpty {
            bundlePathByTypeCache.withLock { cache in
                for (key, value) in pathMap { cache[key] = value }
            }
        }
        return result
    }

    /// Parses `xcrun simctl list runtimes -j`, keeping available iOS runtimes
    /// sorted newest-first and caching supported device type bundle paths.
    static func parseRuntimesJSON(_ data: Data) throws -> [SimulatorRuntime] {
        struct Payload: Decodable {
            struct RawSupportedType: Decodable {
                let identifier: String
                let bundlePath: String?
            }
            struct RawRuntime: Decodable {
                let identifier: String
                let name: String?
                let version: String
                let isAvailable: Bool?
                let supportedDeviceTypes: [RawSupportedType]?
            }
            let runtimes: [RawRuntime]
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw CortaIPCError(
                code: "SIMCTL_PARSE_FAILED",
                message: "Failed to parse runtimes from xcrun simctl.")
        }

        var pathMap: [String: String] = [:]
        var result: [SimulatorRuntime] = []
        for raw in payload.runtimes {
            guard raw.identifier.hasPrefix(iosRuntimePrefix),
                raw.isAvailable ?? false
            else { continue }
            var supportedIDs: Set<String> = []
            for entry in raw.supportedDeviceTypes ?? [] {
                supportedIDs.insert(entry.identifier)
                if let path = entry.bundlePath, !path.isEmpty { pathMap[entry.identifier] = path }
            }
            let displayName = raw.name ?? "iOS \(raw.version)"
            result.append(SimulatorRuntime(
                identifier: raw.identifier,
                name: displayName,
                version: raw.version,
                isAvailable: true,
                supportedDeviceTypeIdentifiers: supportedIDs))
        }
        if !pathMap.isEmpty {
            bundlePathByTypeCache.withLock { cache in
                for (key, value) in pathMap { cache[key] = value }
            }
        }
        return result.sorted {
            compareRuntimeVersions($0.version, $1.version) == .orderedDescending
        }
    }
}
