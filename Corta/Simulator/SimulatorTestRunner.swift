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

/// Opt-in, simulator-only companion for iOS 27.3+. Never starts XCTest or
/// launches an app on the user's behalf. Input still goes through the router's
/// authorization, device reservation and recording exclusion.
actor SimulatorTestRunner {
    static let shared = SimulatorTestRunner()
    private var directory: URL?
    private var inFlight = false
    private let unavailable = CortaIPCError(code: "RUNNER_UNAVAILABLE",
        message: "Start CortaProbe on the selected iOS 27.3+ simulator, or use 0 or 180 degrees.")

    nonisolated static func enabled(_ id: String) -> Bool {
        guard let target = DiagnosticsEnvironment.xcuiDevice() else { return false }
        return UUID(uuidString: id) == target
    }

    func isReady(udid: String) async -> Bool {
        guard Self.enabled(udid), let folder = try? await container(udid) else { return false }
        let file = folder.appendingPathComponent("corta-ready")
        guard let session = try? String(contentsOf: file, encoding: .utf8),
              UUID(uuidString: session) != nil,
              let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              abs(modified.timeIntervalSinceNow) <= 15 else {
            directory = nil
            return false
        }
        return true
    }

    func setAngle(_ degrees: Int, udid: String) async throws {
        let result = try await request(["angle": String(degrees)], udid: udid)
        guard let actual = Int(String(decoding: result, as: UTF8.self)), abs(actual - degrees) <= 2 else {
            throw CortaIPCError(code: "HINGE_UNVERIFIED", message: "The requested angle could not be confirmed.")
        }
    }

    func hierarchy(udid: String) async throws -> Data {
        guard let bundle = DiagnosticsEnvironment.xcuiBundle() else { throw unavailable }
        guard await isReady(udid: udid) else { throw unavailable }
        // XCTest can wait five seconds for a newly launched app to idle.
        // Only read-only lookups get the longer deadline.
        return try await request(["bundle": bundle, "alerts": "1"], udid: udid, timeout: 8)
    }

    private func container(_ udid: String) async throws -> URL {
        if let directory, FileManager.default.fileExists(atPath: directory.path) { return directory }
        let result = try await SimctlManager.runSimctl(["get_app_container", udid,
            "dev.noahqin.corta.tests.CortaProbeTests.xctrunner", "data"], timeoutSeconds: 3)
        let path = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, path.hasPrefix("/") else { throw unavailable }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Documents")
        directory = folder
        return folder
    }

    private func request(_ fields: [String: String], udid: String, timeout: Int = 3) async throws -> Data {
        guard Self.enabled(udid), !inFlight else { throw unavailable }
        inFlight = true
        defer { inFlight = false }
        let folder = try await container(udid)
        let ready = folder.appendingPathComponent("corta-ready")
        guard let session = try? String(contentsOf: ready, encoding: .utf8), UUID(uuidString: session) != nil
        else {
            directory = nil
            throw unavailable
        }
        var command = fields
        let id = UUID().uuidString
        command["id"] = id
        command["session"] = session
        command["expires"] = String(Date().addingTimeInterval(TimeInterval(timeout)).timeIntervalSince1970)
        let source = folder.appendingPathComponent("corta-request")
        let response = folder.appendingPathComponent("corta-" + id)
        try Task.checkCancellation()
        try JSONEncoder().encode(command).write(to: source, options: .atomic)
        defer {
            try? FileManager.default.removeItem(at: response)
            if let data = try? Data(contentsOf: source),
               (try? JSONDecoder().decode([String: String].self, from: data))?["id"] == id {
                try? FileManager.default.removeItem(at: source)
            }
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        repeat {
            try await Task.sleep(for: .milliseconds(8))
            if let handle = try? FileHandle(forReadingFrom: response) {
                defer { try? handle.close() }
                // Reject responses from an earlier session, without polling
                // the heartbeat file on every iteration.
                guard (try? String(contentsOf: ready, encoding: .utf8)) == session else {
                    directory = nil
                    throw unavailable
                }
                return try handle.read(upToCount: 2_097_153) ?? Data()
            }
        } while ContinuousClock.now < deadline
        directory = nil
        throw unavailable
    }
}
