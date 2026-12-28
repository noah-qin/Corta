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
import Foundation

/// One-shot requests. The live display and input streams own separate connections.
nonisolated enum AndroidEmulatorControl {
    typealias Message = AndroidEmulatorMessages

    @concurrent static func request(_ serial: String, _ method: String, _ payload: [UInt8]) async throws -> [UInt8] {
        try Task.checkCancellation()
        let failure = CortaIPCError(code: "CONTROL_UNAVAILABLE", message: "Emulator control unavailable: \(method).")
        guard let endpoint = AndroidEmulatorDiscovery.endpoint(forSerial: serial),
            let client = AndroidGRPCConnection(endpoint: endpoint) else { throw failure }
        let reply = AsyncStream<[UInt8]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer {
            client.close()
            reply.continuation.finish()
        }
        client.call(method: method, message: payload, onMessage: { bytes in
            reply.continuation.yield(Array(bytes))
        }, onClose: { _ in reply.continuation.finish() })
        let result = await withTaskGroup(of: [UInt8]?.self) { group in
            group.addTask {
                for await value in reply.stream { return value }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? nil
        }
        try Task.checkCancellation()
        guard let result else { throw failure }
        return result
    }

    static func screenshot(_ serial: String) async throws -> Data {
        let result = try await request(serial, "getScreenshot", [])
        guard let png = Message.nested(4, in: result[...]), png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw CortaIPCError(code: "SCREENSHOT_FAILED", message: "Emulator returned no PNG.")
        }
        return Data(png)
    }

    static func orientation(_ serial: String) async -> SimctlManager.PhysicalOrientation? {
        let size = Message.field(3, varint: 64) + Message.field(4, varint: 64)
        guard let image = try? await request(serial, "getScreenshot", size) else { return nil }
        return Message.frame(from: image[...])?.display.orientation
    }

    static func setPosture(_ posture: Message.Posture, serial: String) async throws {
        _ = try await request(serial, "setPosture", Message.field(3, varint: posture.rawValue))
    }

    static func displayMode(serial: String) async throws -> Message.Mode {
        let response = try await request(serial, "getDisplayMode", [])
        guard let mode = Message.displayMode(response) else {
            throw CortaIPCError(code: "DISPLAY_UNAVAILABLE", message: "Unknown emulator display mode.")
        }
        return mode
    }

    static func setDisplayMode(_ mode: Message.Mode, serial: String, udid: String) async throws {
        guard let size = AndroidEmulatorManager.metadata(for: udid)?.modeSizes[mode] else {
            throw CortaIPCError(code: "UNSUPPORTED_DEVICE", message: "The AVD does not declare this display mode.")
        }
        let initial = try await displayMode(serial: serial)
        if let geometry = await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial) {
            guard geometry.supports(size) else {
                throw CortaIPCError(code: "UNSUPPORTED_DEVICE", message: "This runtime does not expose this mode.")
            }
            if initial == mode, geometry.activePanel == size { return }
        }
        _ = try await request(serial, "setDisplayMode", Message.displayModeRequest(mode))
        let deadline = ContinuousClock.now + .seconds(6)
        var retried = false
        repeat {
            try await Task.sleep(for: .milliseconds(200))
            if !retried, deadline - ContinuousClock.now < .seconds(4) {
                retried = true
                try await retryPreset(mode, serial: serial, udid: udid)
            }
            guard try await displayMode(serial: serial) == mode else { continue }
            guard let geometry = await AndroidEmulatorManager.displayGeometry(for: udid, serial: serial),
                let active = geometry.activePanel,
                active == size || (active.width == size.height && active.height == size.width) else { continue }
            AndroidEmulatorManager.cacheGeometry(geometry, for: udid)
            return
        } while ContinuousClock.now < deadline
        throw CortaIPCError(code: "DISPLAY_MODE_UNCHANGED",
            message: L10n.text("simulator.sidebar.modeUnchanged"))
    }

    /// A rapid second request can be acknowledged while Qt is still
    /// changing panels. Retry the same absolute preset once, after checking
    /// the serial still belongs to the selected AVD. Never override wm size.
    private static func retryPreset(_ mode: Message.Mode, serial: String, udid: String) async throws {
        guard let sdk = AndroidSDKLocator.locate(),
              let name = AndroidEmulatorManager.avdName(from: udid) else { return }
        let target = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "emu", "avd", "name"],
            environment: sdk.environment, timeoutSeconds: 2)
        guard target.status == 0, String(decoding: target.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline).first.map(String.init) == name else { return }
        try Task.checkCancellation()
        _ = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "emu", "resize-display", String(mode.rawValue)],
            environment: sdk.environment, timeoutSeconds: 2)
    }

    static func hinge(_ angle: Double, serial: String) async throws {
        guard (0...180).contains(angle) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "The hinge angle must be between 0 and 180 degrees.")
        }
        _ = try await request(serial, "setPhysicalModel", Message.physical(10, [Float(angle)]))
    }
}
