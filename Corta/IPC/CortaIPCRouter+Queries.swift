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

extension CortaIPCRouter {
    private static func liveScreenSize(_ id: String, sidebar: SimulatorSidebarViewController?) -> CGSize? {
        if let model = sidebar?.model, model.device?.udid == id, !model.isAndroid, model.hasLiveStream,
            model.liveSurfaceSize.width > 0, model.liveSurfaceSize.height > 0 {
            let size = model.liveSurfaceSize
            return model.orientation.isLandscape ? CGSize(width: size.height, height: size.width) : size
        }
        return nil
    }

    static func screenSize(
        _ id: String, sidebar: SimulatorSidebarViewController?, canCapture: Bool
    ) async throws -> CGSize {
        if let size = liveScreenSize(id, sidebar: sidebar) { return size }
        return try await SimulatorAutomation.screenSize(udid: id, canCapture: canCapture)
    }

    static func point(_ x: Double, _ y: Double, pixels: Bool, size: CGSize?) throws -> CGPoint {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0 else { throw invalid }
        if pixels {
            guard let size, x < size.width, y < size.height else { throw invalid }
            return CGPoint(x: x / size.width, y: y / size.height)
        }
        guard x <= 1, y <= 1 else { throw invalid }
        return CGPoint(x: x, y: y)
    }

    private static func inspect(
        _ params: CortaIPCParams, device: CortaIPCDevice, sidebar: SimulatorSidebarViewController?,
        data: inout CortaIPCData
    ) async throws {
        let observed = try await SimulatorAutomation.inspect(
            udid: device.udid, sizeHint: liveScreenSize(device.udid, sidebar: sidebar),
            requiresID: params.selector != nil)
        data.source = observed.source
        data.elements = observed.elements.filter { element in
            (params.text.map { element.text.localizedCaseInsensitiveContains($0) } ?? true)
                && (params.selector.map { element.identifier == $0 } ?? true)
        }
    }

    static func query(
        _ action: CortaIPCAction, _ params: CortaIPCParams, device: CortaIPCDevice,
        data: CortaIPCData, sidebar: SimulatorSidebarViewController?
    ) async throws -> CortaIPCData {
        let search = params.selector != nil || params.text != nil
        let timeout = try queryTimeout(action, params, device: device, search: search)
        let deadline = ContinuousClock.now + .seconds(timeout)
        guard action == .simWait else {
            return try await observe(action, params, device: device, data: data, sidebar: sidebar)
        }
        return try await withThrowingTaskGroup(of: CortaIPCData.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                throw CortaIPCError(code: "WAIT_TIMEOUT", message: "Requested condition was not observed.")
            }
            group.addTask {
                try await observe(action, params, device: device, data: data, sidebar: sidebar)
            }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    private static func observe(
        _ action: CortaIPCAction, _ params: CortaIPCParams, device: CortaIPCDevice,
        data: CortaIPCData, sidebar: SimulatorSidebarViewController?
    ) async throws -> CortaIPCData {
        let search = params.selector != nil || params.text != nil
        var data = data
        while true {
            try Task.checkCancellation()
            if data.state != "Booted" {
                data.state = try await list(device.platform).first { $0.udid == device.udid }?.state
            }
            if data.state == "Booted" {
                if params.bundleId != nil {
                    data.foreground = try await AndroidEmulatorManager.foreground(udid: device.udid)
                }
                if params.bundleId == nil || params.bundleId == data.foreground {
                    if action == .simWait && !search {
                        if let size = try? await SimulatorAutomation.screenSize(udid: device.udid) {
                            data.width = Int(size.width)
                            data.height = Int(size.height)
                            return data
                        }
                    } else {
                        try await inspect(params, device: device, sidebar: sidebar, data: &data)
                        if action == .simInspect || data.elements?.isEmpty == false { return data }
                    }
                }
            }
            if action != .simWait { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let code = action == .simAssert ? "ASSERTION_FAILED" : "NOT_FOUND"
        throw CortaIPCError(code: code, message: "Requested condition was not observed.")
    }

    private static func queryTimeout(
        _ action: CortaIPCAction, _ params: CortaIPCParams, device: CortaIPCDevice, search: Bool
    ) throws -> Double {
        let android = device.platform == "android"
        if !android && params.bundleId != nil { throw SimulatorAutomation.unsupported }
        let timeout = params.timeout ?? 15
        guard (1...120).contains(timeout), search || [.simWait, .simInspect].contains(action),
            params.text?.isEmpty != true, params.selector?.isEmpty != true else { throw invalid }
        return timeout
    }
}
