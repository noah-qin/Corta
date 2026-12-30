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
import SwiftUI

/// WindowManager follows the guest's user rotation policy. A physical turn
/// changes the sensor, and an app can still request a specific orientation.
nonisolated enum AndroidRotationPolicy: Equatable, Sendable {
    case automatic
    case locked(Int)

    static func parse(_ output: String) -> Self? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "free" { return .automatic }
        if let match = text.wholeMatch(of: /lock\s+([0-3])/), let turns = Int(match.1) { return .locked(turns) }
        return nil
    }

    private var arguments: [String] {
        switch self {
        case .automatic: ["free"]
        case .locked(let turns): ["lock", String(turns)]
        }
    }

    static func read(serial: String) async throws -> Self? {
        try await parse(run(serial, []))
    }

    func apply(serial: String, udid: String) async throws {
        guard let name = AndroidEmulatorManager.avdName(from: udid),
              try await AndroidEmulatorManager.runningAVDName(serial) == name,
              AndroidEmulatorManager.cachedSerial(for: udid) == serial else { throw CancellationError() }
        try await verify { arguments in
            guard AndroidEmulatorManager.cachedSerial(for: udid) == serial else { throw CancellationError() }
            return try await Self.run(serial, arguments)
        }
    }

    func verify(_ command: ([String]) async throws -> String) async throws {
        _ = try await command(arguments)
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(125)) }
            if Self.parse(try await command([])) == self { return }
        }
        throw CortaIPCError(code: "ROTATION_UNCONFIRMED", message: "Android did not confirm rotation lock.")
    }

    private static func run(_ serial: String, _ args: [String]) async throws -> String {
        try Task.checkCancellation()
        guard let sdk = AndroidSDKLocator.locate() else { throw CancellationError() }
        let result = try await AndroidEmulatorManager.runProcess(
            executable: sdk.adbPath, arguments: ["-s", serial, "shell", "wm", "user-rotation"] + args,
            environment: sdk.environment, timeoutSeconds: 4)
        guard result.status == 0 else {
            throw CortaIPCError(code: "ROTATION_UNCONFIRMED", message: "Android did not confirm rotation lock.")
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }
}

extension SimulatorSidebarModel {
    func loadRotationPolicy() async {
        guard let target = actionTarget, target.isAndroid, let serial = target.androidSerial else { return }
        let version = rotationPolicyVersion
        let policy = try? await AndroidRotationPolicy.read(serial: serial)
        guard !Task.isCancelled, actionTarget == target, rotationPolicyVersion == version else { return }
        androidRotationPolicy = policy
    }
}
