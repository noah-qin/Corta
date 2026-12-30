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
import Testing

@testable import Corta

@MainActor
struct SimulatorOfflineIsolationTests {
    @Test(arguments: ["ios", "android"])
    func externalShutdownReconcilesOnlyTheOriginalDevice(platform: String) {
        let android = platform == "android"
        let current = CortaIPCDevice(udid: android ? "android:Twin" : "abcd", name: "Twin",
                                     runtime: "1", state: "Booted", platform: platform)
        var stopped = current
        stopped.state = "Shutdown"
        if !android { stopped.udid = "ABCD" }
        var peer = current
        peer.udid = android ? "android:twin" : "1234"
        let rows = [peer, stopped]
        let snapshot = SimulatorDeviceInventory(ios: .success(android ? [] : rows),
                                                android: .success(android ? rows : []), previous: [current])
        let selection = snapshot.selection(among: snapshot.devices, current: current,
                                           preferredUDID: nil, autoAttachBooted: true)
        #expect(selection == .reconcile(stopped))
    }

    @Test(arguments: ["starting", "saving"], ["ios", "android"])
    func recordingBlocksOnlyItsOwnPanel(phase: String, platform: String) throws {
        let recordings = SimulatorRecordings()
        let id = platform == "android" ? "android:Twin" : "abcd"
        let same = platform == "android" ? id : "ABCD"
        let peer = platform == "android" ? "android:twin" : "1234"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let entry = try recordings.reserve(id, owner: "pane", destination: url)
        defer { try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent()) }
        if phase == "saving" { entry.state = phase }
        #expect(recordings.state(same, owner: "pane") == phase)
        #expect(recordings.state(same, owner: "ui:peer") == "busy")
        do {
            try recordings.beginDisplayChange(same)
            Issue.record("The active recording lost its panel reservation")
        } catch let error as CortaIPCError {
            #expect(error.code == "RECORD_BUSY")
        }
        try recordings.beginDisplayChange(peer)
        defer { recordings.endDisplayChange(peer) }
        if phase == "saving" {
            recordings.complete(entry, id: same, failure: nil)
            #expect(recordings.output(id, owner: "pane") == url.path)
            #expect(recordings.output(id, owner: "ui:peer") == nil)
        } else {
            recordings.abandonStartup(entry, id: same)
        }
        try recordings.beginDisplayChange(same)
        recordings.endDisplayChange(same)
        #expect(!recordings.blocksPose(id))
        #expect(recordings.blocksPose(peer))
    }

    @Test func concurrentCapturePublicationKeepsOneWholePayload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("capture.png")
        let payloads = [Data(repeating: 17, count: 8192), Data(repeating: 23, count: 16384)]
        let winners = try await withThrowingTaskGroup(of: Data?.self) { group in
            for payload in payloads {
                group.addTask {
                    do {
                        try SimulatorTempStorage.publish(payload, to: url)
                        return payload
                    } catch let error as CortaIPCError where error.code == "OUTPUT_FAILED" {
                        return nil
                    }
                }
            }
            var results: [Data] = []
            for try await result in group {
                if let result { results.append(result) }
            }
            return results
        }
        let saved = try Data(contentsOf: url)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(winners == [saved])
        #expect(remaining == ["capture.png"])
    }
}
