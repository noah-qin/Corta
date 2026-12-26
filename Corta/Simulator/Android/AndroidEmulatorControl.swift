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

    static func hinge(_ angle: Double, serial: String) async throws {
        guard (0...180).contains(angle) else {
            throw CortaIPCError(code: "INVALID_PARAMS", message: "The hinge angle must be between 0 and 180 degrees.")
        }
        _ = try await request(serial, "setPhysicalModel", Message.physical(10, [Float(angle)]))
    }
}
