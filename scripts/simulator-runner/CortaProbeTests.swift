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
import XCTest

/// A developer starts this explicitly on a disposable simulator. There is no
/// listening socket. Every request is scoped to this runner's data container.
@MainActor final class CortaProbeTests: XCTestCase {
    func testServe() async throws {
        let folder = URL.documentsDirectory
        let ready = folder.appendingPathComponent("corta-ready")
        let request = folder.appendingPathComponent("corta-request")
        let session = UUID().uuidString
        try? FileManager.default.removeItem(at: request)
        try session.write(to: ready, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: ready) }
        print("Corta test runner ready")
        var deadline = Date().addingTimeInterval(180)
        var heartbeat = Date().addingTimeInterval(5)
        while Date() < deadline {
            if Date() >= heartbeat {
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: ready.path)
                heartbeat = Date().addingTimeInterval(5)
            }
            guard let input = try? Data(contentsOf: request), input.count < 1024,
                  let command = try? JSONDecoder().decode([String: String].self, from: input),
                  command["session"] == session, let id = command["id"], UUID(uuidString: id) != nil
            else {
                try await Task.sleep(for: .milliseconds(16))
                continue
            }
            try? FileManager.default.removeItem(at: request)
            let output = folder.appendingPathComponent("corta-" + id)
            if command["stop"] != nil { return }
            guard let stamp = command["expires"].flatMap(Double.init),
                  Date().timeIntervalSince1970 < stamp else { continue }
            let response = try await reply(command)
            guard Date().timeIntervalSince1970 < stamp else { continue }
            try response.write(to: output, options: .atomic)
            Task {
                try? await Task.sleep(for: .seconds(12))
                try? FileManager.default.removeItem(at: output)
            }
            deadline = Date().addingTimeInterval(180)
        }
    }

    private func reply(_ command: [String: String]) async throws -> Data {
        if let angle = command["angle"].flatMap(Int.init), (0...180).contains(angle),
           let hinge = XCUIDevice.shared.hinge {
            hinge.angle = CGFloat(angle) * .pi / 180
            // The setter returns before the motion service reaches the target.
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                try await Task.sleep(for: .milliseconds(24))
                let measured = Int((hinge.angle * 180 / .pi).rounded())
                if abs(measured - angle) <= 2 { return Data(String(measured).utf8) }
            } while ContinuousClock.now < deadline
            return Data()
        }
        guard let bundle = command["bundle"], !bundle.isEmpty else { return Data() }
        let app = XCUIApplication(bundleIdentifier: bundle)
        guard app.state == .runningForeground, let root = try? app.snapshot() else { return Data() }
        // A system permission sheet belongs to SpringBoard. A query scoped
        // to an app must never enumerate the home screen or another app.
        // Limit the optional lookup to the blocking alert and recheck focus.
        var target: any XCUIElementSnapshot = root
        if command["alerts"] == "1", bundle != "com.apple.springboard" {
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            if alert.exists {
                guard let sheet = try? alert.snapshot(), app.state == .runningForeground else { return Data() }
                target = sheet
            }
        }
        guard app.state == .runningForeground else { return Data() }
        return try elements(target, in: root)
    }

    private func elements(_ target: any XCUIElementSnapshot, in root: any XCUIElementSnapshot) throws -> Data {
        // On Duo the application snapshot can stay in the digitizer's
        // portrait axes after the inner UIWindow has turned landscape.
        // A matching, full-screen window is authoritative. Never stretch
        // an arbitrary sheet or a smaller split view across the display.
        let appFrame = root.frame
        let area = root.children.first {
            $0.elementType == .window && abs($0.frame.width - appFrame.height) <= 1
                && abs($0.frame.height - appFrame.width) <= 1
                && abs($0.frame.minX - appFrame.minX) <= 1 && abs($0.frame.minY - appFrame.minY) <= 1
        }?.frame ?? appFrame
        guard !area.isEmpty else { return Data() }
        var rows = [[String: Any]]()
        func visit(_ node: any XCUIElementSnapshot, _ depth: Int) {
            guard depth < 32, rows.count < 400, node.elementType != .secureTextField else { return }
            let rect = node.frame.intersection(area)
            if !rect.isEmpty {
                let bounds = [(rect.minX - area.minX) / area.width, (rect.minY - area.minY) / area.height,
                              (rect.maxX - area.minX) / area.width, (rect.maxY - area.minY) / area.height]
                rows.append(["identifier": String(node.identifier.prefix(160)), "role": "\(node.elementType)",
                             "text": String(node.label.prefix(256)), "bounds": bounds, "depth": depth])
            }
            for child in node.children { visit(child, depth + 1) }
        }
        visit(target, 0)
        return try JSONSerialization.data(withJSONObject: rows)
    }
}
