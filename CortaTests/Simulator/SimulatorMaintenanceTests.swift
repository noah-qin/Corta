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
import CortaIPC
import Synchronization
import Testing

@testable import Corta

@MainActor
struct SimulatorMaintenanceTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("Twin.avd") }
    private var index: URL { root.appendingPathComponent("Twin.ini") }
    private var image: URL { directory.appendingPathComponent("userdata-qemu.img") }
    private let device = "android:Twin"
    private let header = "List of devices attached\n"

    private func populate() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("AvdId=Twin".utf8).write(to: directory.appendingPathComponent("config.ini"))
        try Data("path=\(directory.path)".utf8).write(to: index)
        try Data("retain".utf8).write(to: image)
    }

    @Test func onlyAuthoritativeAbsenceConfirmsShutdown() async throws {
        let stopped = try await AndroidEmulatorManager.confirmedSerial(named: "Twin", listing: header) { _ in
            Issue.record("Unexpected identity lookup")
            return ""
        }
        #expect(stopped == nil)
        let online = header + "emulator-5554\tdevice\n"
        let serial = try await AndroidEmulatorManager.confirmedSerial(named: "Twin", listing: online) { _ in "Twin" }
        #expect(serial == "emulator-5554")
        for bad in ["", header + "emulator-5554 offline", online + "emulator-5556 device"] {
            await #expect(throws: CortaIPCError.self) {
                try await AndroidEmulatorManager.confirmedSerial(named: "Twin", listing: bad) { _ in "Twin" }
            }
        }
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.waitForShutdown(of: "emulator-5554", timeout: .zero) { "emulator-5554" }
        }
    }

    @Test(arguments: ["offline", "device"])
    func shutdownRechecksTransientADBEntries(state: String) async throws {
        let serial = "emulator-5554"
        let listing = header + "emulator-5556\tdevice\n"
        let checks = Mutex(0)
        try await AndroidEmulatorManager.waitForShutdown(of: serial) {
            let first = checks.withLock {
                $0 += 1
                return $0 == 1
            }
            let snapshot = first ? listing + "\(serial)\t\(state)\n" : listing
            return try await AndroidEmulatorManager.confirmedSerial(named: "Twin", listing: snapshot) {
                guard $0 != serial else { throw AndroidEmulatorManager.unconfirmedShutdown }
                return "Other"
            }
        }
        #expect(checks.withLock { $0 } == 2)
    }

    @Test func shutdownRequiresOwnedProcessToExitEvenAfterADBDisconnects() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let serial = "emulator-5554"
        let launch = SimulatorLifecycleTracker.AndroidLaunch(process: process, serial: serial)
        await #expect(throws: AndroidEmulatorManager.unconfirmedShutdown) {
            try await AndroidEmulatorManager.waitForShutdown(of: serial, launch: launch, timeout: .zero) { nil }
        }
        #expect(process.isRunning)
    }

    @Test func shutdownRejectsUnconfirmedReplacementAndCancellation() async {
        let serial = "emulator-5554"
        await #expect(throws: AndroidEmulatorManager.unconfirmedShutdown) {
            try await AndroidEmulatorManager.waitForShutdown(of: serial, timeout: .zero) {
                throw AndroidEmulatorManager.unconfirmedShutdown
            }
        }
        await #expect(throws: CancellationError.self) {
            try await AndroidEmulatorManager.waitForShutdown(of: serial) { throw CancellationError() }
        }
        do {
            try await AndroidEmulatorManager.waitForShutdown(of: serial, timeout: .zero) { "emulator-5556" }
            Issue.record("A replacement emulator was mistaken for a completed shutdown")
        } catch {
            #expect((error as? CortaIPCError)?.code == "DEVICE_CHANGED")
        }
    }

    @Test func failedShutdownOrReplacedIndexNeverYieldsADiskTarget() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try populate()
        let indexURL = index
        let original = try Data(contentsOf: index)
        await #expect(throws: CancellationError.self) {
            try await AndroidEmulatorManager.stoppedTarget(udid: device, root: root) { _ in throw CancellationError() }
        }
        #expect(try Data(contentsOf: index) == original)
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.stoppedTarget(udid: device, root: root) { _ in
                try original.write(to: indexURL, options: .atomic)
            }
        }
        #expect(try Data(contentsOf: image) == Data("retain".utf8))
        #expect(try Data(contentsOf: index) == original)
    }

    @Test func externalIndexDoesNotAuthorizeRemovalOfEitherDirectory() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try populate()
        let custom = root.appendingPathComponent("Custom.avd")
        try FileManager.default.copyItem(at: directory, to: custom)
        let original = Data("path=\(custom.path)".utf8)
        try original.write(to: index)
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.deleteAVD(udid: device, avdRootOverride: root)
        }
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.erase(udid: device, avdRootOverride: root)
        }
        #expect(try Data(contentsOf: index) == original)
        #expect(try Data(contentsOf: image) == Data("retain".utf8))
        #expect(try Data(contentsOf: custom.appendingPathComponent(image.lastPathComponent)) == Data("retain".utf8))
    }

    @Test func lockedOrMismatchedDirectoryRetainsIndexAndImage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try populate()
        let lock = directory.appendingPathComponent("hardware-qemu.ini.lock")
        try Data().write(to: lock)
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.deleteAVD(udid: device, avdRootOverride: root)
        }
        try FileManager.default.removeItem(at: lock)
        try Data("AvdId=Other".utf8).write(to: directory.appendingPathComponent("config.ini"))
        await #expect(throws: CortaIPCError.self) {
            try await AndroidEmulatorManager.deleteAVD(udid: device, avdRootOverride: root)
        }
        #expect(FileManager.default.fileExists(atPath: index.path))
        #expect(try Data(contentsOf: image) == Data("retain".utf8))
    }

    @Test func staleSelectionIsNotConfirmedByNameOrIdentifierAlone() throws {
        let target = CortaIPCDevice(udid: device, name: "Twin", runtime: "35", state: "Shutdown", platform: "android")
        var running = target
        running.state = "Booted"
        for rows in [[], [running], [target, target]] {
            #expect(throws: CortaIPCError.self) {
                try SimulatorSidebarViewController.verifyManagementTarget(target, rows: rows)
            }
        }
        try SimulatorSidebarViewController.verifyManagementTarget(target, rows: [target])
    }

    private func prepareDeviceFolder(_ id: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Foundation may shorten /private/var to the /var symlink.
        let canonical = try #require(realpath(root.path, nil))
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical)).appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func bootIdentityRequiresTheCurrentLaunchWhenSimctlOmitsLastBootedAt() throws {
        let id = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try prepareDeviceFolder(id)
        let meta = folder.appendingPathComponent("device.plist")
        let path = folder.appendingPathComponent("data").path
        let listing = Data("""
            {"devices":{"iOS":[{"udid":"\(id)","state":"Booted","dataPath":"\(path)",
            "lastUsedAt":"2026-01-01T00:00:00Z"}]}}
            """.utf8)
        func stamp() -> String? { SimctlManager.bootStamp(id, in: listing) }
        var info: [String: Any] = [
            "UDID": id, "state": 3, "lastUsedAt": Date(timeIntervalSince1970: 1_767_225_600),
            "launchdJobHostBootSessionUUID": UUID().uuidString, "launchdJobCoalitionID": 42,
        ]
        func write() throws {
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: meta, options: .atomic)
        }

        #expect(stamp() == nil)
        try write()
        let first = try #require(stamp())
        #expect(stamp() == first)
        // A different job may start within the same timestamp granularity.
        info["launchdJobCoalitionID"] = 43
        try write()
        let second = try #require(stamp())
        #expect(second != first)
        info["lastUsedAt"] = Date(timeIntervalSince1970: 1_767_225_601)
        try write()
        #expect(stamp() == nil)
        info["lastUsedAt"] = Date(timeIntervalSince1970: 1_767_225_600)
        info["UDID"] = UUID().uuidString
        try write()
        #expect(stamp() == nil)
        info["UDID"] = id
        info["state"] = 1
        try write()
        #expect(stamp() == nil)
        info["state"] = 3
        try write()
        let other = folder.appendingPathComponent("replacement.plist")
        try FileManager.default.moveItem(at: meta, to: other)
        try FileManager.default.createSymbolicLink(at: meta, withDestinationURL: other)
        #expect(stamp() == nil)
        try FileManager.default.removeItem(at: meta)
        info["launchdJobCoalitionID"] = nil
        try write()
        #expect(stamp() == nil)
    }

    @Test func ownershipIsBoundToTheBootAndNotJustTheUDID() async throws {
        let tracker = SimulatorLifecycleTracker()
        tracker.markBootedByCorta(udid: device) { true }
        let boot = try #require(await tracker.verifiedBoot(device))
        tracker.markBootedByCorta(udid: device) { false }
        #expect(!tracker.stillOwns(boot, udid: device))
        #expect(await tracker.verifiedBoot(device) == nil)
        let drained = try #require(tracker.drainBoots()[device])
        let matches = await drained.matches()
        #expect(!matches)
        let listing = Data("""
            {"devices":{"iOS":[{"udid":"A","state":"Booted","lastBootedAt":"stamp"},
            {"udid":"B","state":"Shutdown","lastBootedAt":"stamp"},{"udid":"C","state":"Booted"},
            {"udid":"D","state":"Booted","isAvailable":false,"lastBootedAt":"stamp"}]}}
            """.utf8)
        #expect(SimctlManager.bootStamp("a", in: listing) == "stamp")
        #expect(SimctlManager.bootStamp("B", in: listing) == nil)
        #expect(SimctlManager.bootStamp("C", in: listing) == nil)
        #expect(SimctlManager.bootStamp("D", in: listing) == nil)
    }
}

extension SimulatorMaintenanceTests {
    @Test func cancelledStartupEndsTheManagementWaitWithoutRunningIt() async throws {
        let recordings = SimulatorRecordings()
        let entry = try recordings.reserve(device, owner: "pane", destination: root)
        defer { try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent()) }
        let operation = Task {
            try await recordings.withDeviceChange(device) {
                Issue.record("Management continued after startup failed")
            }
        }
        defer { operation.cancel() }
        await waitUntil("waiting for startup") { recordings.managing.contains(device) }
        recordings.abandonStartup(entry, id: device)
        await #expect(throws: CortaIPCError.self) { try await operation.value }
        #expect(!recordings.isBusy(device))
    }

    @Test(arguments: [true, false])
    func managementWaitsForExportAndStopsOnFailure(fails: Bool) async throws {
        let recordings = SimulatorRecordings()
        let entry = try recordings.reserve(device, owner: "pane", destination: root)
        defer { try? FileManager.default.removeItem(at: entry.local.deletingLastPathComponent()) }
        entry.state = "saving"
        var executions = 0
        let operation = Task {
            try await recordings.withDeviceChange(device) {
                #expect(entry.state == "saved")
                #expect(recordings.isBusy(device))
                executions += 1
            }
        }
        defer { operation.cancel() }
        await waitUntil("waiting for the active recording") { recordings.managing.contains(device) }
        #expect(executions == 0)
        await #expect(throws: CortaIPCError.self) {
            try await recordings.withDeviceChange(device) { executions += 1 }
        }
        let failure = CortaIPCError(code: "RECORD_EXPORT_FAILED", message: "fixture")
        recordings.complete(entry, id: device, failure: fails ? failure : nil)
        if fails {
            await #expect(throws: failure) { try await operation.value }
            #expect(recordings.state(device, owner: "pane") == "failed")
        } else {
            try await operation.value
            #expect(recordings.state(device, owner: "pane") == "saved")
        }
        #expect(executions == (fails ? 0 : 1))
        #expect(recordings.managing.isEmpty)
    }

    @Test(arguments: [true, false])
    func permanentPaneRemovalReleasesFailedSlotAndRetainsBytes(closeFirst: Bool) throws {
        let recordings = SimulatorRecordings()
        var files: [URL] = []
        defer {
            for file in files { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
        for index in 0..<8 {
            let id = "android:fixture-\(index)"
            let entry = try recordings.reserve(id, owner: id, destination: root)
            files.append(entry.local)
            try Data("recover".utf8).write(to: entry.local)
            entry.state = "saving"
            if closeFirst && index == 0 {
                recordings.retirePane(id)
                #expect(recordings.isBusy(id))
            }
            recordings.complete(entry, id: id, failure: CortaIPCError(code: "RECORD_EXPORT_FAILED", message: "test"))
        }
        let first = "android:fixture-0"
        if !closeFirst {
            recordings.stopAll(pane: first)
            #expect(recordings.state(first, owner: first) == "failed")
            #expect(throws: CortaIPCError.self) {
                try recordings.reserve(device, owner: "new", destination: root)
            }
            recordings.retirePane(first)
        }
        #expect(!recordings.isBusy(first))
        #expect(recordings.isBusy("android:fixture-1"))
        let next = try recordings.reserve(first, owner: "new", destination: root)
        files.append(next.local)
        #expect(try Data(contentsOf: files[0]) == Data("recover".utf8))
    }
}

extension SimulatorMaintenanceTests {
    @Test func displayChangesAndRecordingsShareTheSameDeviceKey() throws {
        let recordings = SimulatorRecordings()
        try recordings.beginDisplayChange("abcd")
        #expect(recordings.blocksPose("ABCD"))
        #expect(throws: CortaIPCError.self) { try recordings.beginDisplayChange("ABCD") }
        recordings.endDisplayChange("ABCD")
        #expect(!recordings.blocksPose("abcd"))
        try recordings.beginDisplayChange("abcd")
        defer { recordings.endDisplayChange("abcd") }
        #expect(throws: CortaIPCError.self) {
            let entry = try recordings.reserve("ABCD", owner: "pane", destination: root)
            recordings.abandonStartup(entry, id: "ABCD")
        }
        try recordings.beginDisplayChange("android:Twin")
        defer { recordings.endDisplayChange("android:Twin") }
        let other = try recordings.reserve("android:twin", owner: "pane", destination: root)
        recordings.abandonStartup(other, id: "android:twin")
    }

    @Test func closingOneOwnerDuringStartupLeavesOtherWindowsAlone() throws {
        let recordings = SimulatorRecordings()
        let tracker = SimulatorLifecycleTracker()
        let first = UUID()
        let second = UUID()
        tracker.attach(device, window: first)
        tracker.attach(device, window: second)
        tracker.markBootedByCorta(udid: device)
        #expect(!tracker.canClose(device, releasing: first))
        let entry = try recordings.reserve(device, owner: "pane", destination: root)
        defer { recordings.abandonStartup(entry, id: device) }
        let other = try recordings.reserve("android:twin", owner: "other", destination: root)
        defer { recordings.abandonStartup(other, id: "android:twin") }
        recordings.retirePane("pane")
        tracker.attach(nil, window: first)
        #expect(entry.stopRequested && entry.retired)
        #expect(!other.stopRequested && !other.retired)
        #expect(recordings.state(device, owner: "other") == "busy")
        #expect(throws: CortaIPCError.self) { try recordings.beginDisplayChange(device) }
        #expect(tracker.canClose(device, releasing: second))
        #expect(!tracker.canClose("android:twin", releasing: second))
    }
}
