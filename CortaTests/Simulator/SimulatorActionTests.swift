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
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Corta

@MainActor
struct SimulatorActionTests {
    private let first = CortaIPCDevice(udid: "A", name: "Twin", runtime: "27", state: "Booted")
    private let second = CortaIPCDevice(udid: "B", name: "Twin", runtime: "27", state: "Booted")
    private let file = URL(fileURLWithPath: "/fixture.app")

    @Test func delayedInstallRequiresOriginalSelection() async throws {
        for destination in [[first], [second], [second, first], []] {
            let sidebar = SimulatorSidebarViewController()
            sidebar.model.device = first
            let target = try #require(sidebar.model.actionTarget)
            if destination.isEmpty { sidebar.model.device = nil }
            for device in destination { sidebar.model.device = device }
            var calls = 0
            await sidebar.installAndLaunchDroppedApp(file, target: target) { url in
                #expect(url == file)
                calls += 1
                return "fixture"
            }
            let accepted = destination == [first]
            #expect(calls == (accepted ? 1 : 0))
            #expect(sidebar.model.bundleId == (accepted ? "fixture" : nil))
            #expect((sidebar.model.toastMessage != nil) == accepted)
        }
    }

    @Test(arguments: [true, false])
    func lateInstallResultIsDiscarded(fails: Bool) async throws {
        let sidebar = SimulatorSidebarViewController()
        sidebar.model.device = first
        let target = try #require(sidebar.model.actionTarget)
        var dispatched = false
        await sidebar.installAndLaunchDroppedApp(file, target: target) { _ in
            dispatched = true
            sidebar.model.device = second
            sidebar.model.bundleId = "other"
            if fails { throw CocoaError(.fileReadUnknown) }
            return "fixture"
        }
        #expect(dispatched)
        #expect(sidebar.model.bundleId == "other")
        #expect(sidebar.model.toastMessage == nil)
        #expect(sidebar.model.lastError == nil)
        #expect(sidebar.model.hidError == nil)
    }

    @Test(arguments: [true, false])
    func switchingBackDuringAPKInstallInvalidatesTheResult(fails: Bool) async throws {
        let sidebar = SimulatorSidebarViewController()
        let model = sidebar.model
        defer { model.device = nil }
        let original = CortaIPCDevice(
            udid: "android:Twin", name: "Twin", runtime: "35", state: "Booted", platform: "android")
        var other = original
        other.udid = "android:twin"
        model.device = original
        let target = try #require(model.actionTarget)
        let apk = URL(fileURLWithPath: "/demo.apk")
        var dispatched = false
        await sidebar.installAndLaunchDroppedApp(apk, target: target) { url in
            #expect(url == apk)
            dispatched = true
            model.device = other
            model.device = original
            model.bundleId = "current"
            if fails { throw CocoaError(.fileReadUnknown) }
            return "obsolete"
        }
        #expect(dispatched)
        #expect(model.actionTarget != target)
        #expect(model.bundleId == "current")
        #expect(model.toastMessage == nil && model.hidError == nil && model.actionIssue == nil)
    }

    @Test func targetsExpireAcrossWindowsPlatformChangesAndClose() throws {
        let model = SimulatorSidebarModel()
        let other = SimulatorSidebarModel()
        model.device = first
        other.device = first
        let target = try #require(model.actionTarget)
        #expect(other.actionTarget != target)
        model.device?.platform = "android"
        #expect(model.actionTarget != target)
        model.device = first
        #expect(model.actionTarget != target)
        let beforeShutdown = try #require(model.actionTarget)
        model.device?.state = "Shutdown"
        model.device = first
        #expect(model.actionTarget != beforeShutdown)
        let beforeClose = try #require(model.actionTarget)
        model.invalidateActions()
        #expect(model.actionTarget != beforeClose)
    }

    @Test func reusingAnAVDNameCannotRetargetADelayedInstallOrAlert() async throws {
        let name = UUID().uuidString
        let device = CortaIPCDevice(
            udid: "android:" + name, name: "Twin", runtime: "35", state: "Booted", platform: "android")
        let sidebar = SimulatorSidebarViewController()
        let model = sidebar.model
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "original" }
        defer {
            sidebar.stop()
            AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = nil }
        }
        model.device = device
        let target = try #require(model.actionTarget)
        let current = { @MainActor in model.actionTarget == target }
        let serial = try await target.confirmedAppSerial(isCurrent: current) { _ in name }
        #expect(serial == "original")
        await #expect(throws: CortaIPCError.self) {
            try await target.confirmedAppSerial(isCurrent: current) { _ in "AnotherAVD" }
        }
        sidebar.androidScreenStream = AndroidScreenStream(
            udid: device.udid, serial: serial, displaySize: .init(width: 300, height: 500),
            endpointProvider: { _ in nil }, onSurfaceUpdate: { _, _ in }, onFailure: { _ in })
        model.hasLiveStream = true
        model.isShowingApps = true
        await #expect(throws: CortaIPCError.self) {
            try await target.confirmedAppSerial(isCurrent: current) { _ in
                AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "replacement" }
                return name
            }
        }
        model.device = device
        #expect(!model.isShowingApps && model.actionTarget != target)
        sidebar.retireReplacedAndroidStream(for: device.udid)
        #expect(!model.hasLiveStream && sidebar.androidScreenStream == nil)
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = serial }
        model.device = device
        #expect(model.actionTarget != target)
        await sidebar.installAndLaunchDroppedApp(URL(fileURLWithPath: "/fake.apk"), target: target) { _ in
            Issue.record("A reused AVD reopened the old installation request")
            return "obsolete"
        }
    }

    @Test func partialAndroidAppListsDoNotRestoreUninstallableRows() throws {
        let good = SimulatorCommand.Output(status: 0, stdout: Data("package:dev.corta.demo\n".utf8), stderr: Data())
        let bad = SimulatorCommand.Output(status: 1, stdout: Data(), stderr: Data("unavailable".utf8))
        #expect(throws: CortaIPCError.self) { try AndroidEmulatorManager.installedApps(user: good, system: bad) }
        #expect(throws: CortaIPCError.self) { try AndroidEmulatorManager.installedApps(user: bad, system: good) }
        let complete = try AndroidEmulatorManager.installedApps(user: good, system: good)
        #expect(complete.map(\.isSystem) == [false, true])
    }
}

extension SimulatorActionTests {
    @Test func reloadRevokesUninstallUntilNewRowsArrive() {
        let app = SimulatorInstalledApp(bundleID: "one", name: "App", version: nil, isSystem: false, path: nil)
        let system = SimulatorInstalledApp(bundleID: "two", name: "App", version: nil, isSystem: true, path: nil)
        var inventory = SimulatorAppInventory(apps: [app, system])
        #expect(inventory.canUninstall(app))
        #expect(!inventory.canUninstall(system))
        inventory.beginReload()
        #expect(!inventory.canUninstall(app))
        inventory.apps = [system]
        #expect(!inventory.canUninstall(app))
    }

    @Test func aReplacementWithTheSameBundleIDNeedsFreshUninstallConfirmation() {
        let pending = SimulatorInstalledApp(bundleID: "one", name: "App", version: "1", isSystem: false, path: nil)
        let update = SimulatorInstalledApp(bundleID: "one", name: "App", version: "2", isSystem: false, path: nil)
        var inventory = SimulatorAppInventory(apps: [pending])
        #expect(inventory.canUninstall(pending))
        inventory.beginReload()
        inventory.apps = [update]
        #expect(!inventory.canUninstall(pending))
        #expect(inventory.canUninstall(update))
    }

    @Test func duplicateNamesUseOnlyEnoughIdentityToDistinguishTargets() {
        var left = first
        var right = second
        left.udid = "private-A1234"
        right.udid = "private-B1234"
        #expect(SimulatorAppInventory.label(for: left, among: [left]) == "Twin")
        let label = SimulatorAppInventory.label(for: left, among: [left, right])
        #expect(label.hasSuffix("A1234"))
        #expect(!label.contains("private"))
        #expect(label != SimulatorAppInventory.label(for: right, among: [left, right]))
    }
}

extension SimulatorActionTests {
    @Test(arguments: [true, false])
    func multiItemDropRejectsBeforeLoadingAnyProvider(android: Bool) async throws {
        let model = SimulatorSidebarModel()
        model.device = android
            ? CortaIPCDevice(udid: "android:Test", name: "Test", runtime: "35", state: "Booted", platform: "android")
            : first
        let view = SimulatorSidebarView(model: model, liveDisplayController: SimulatorLiveDisplayController())
        let suffix = android ? ".apk" : ".app"
        let expected = URL(fileURLWithPath: "/Demo A" + suffix)
        let reads = Mutex(0)
        func provider(_ url: URL) -> NSItemProvider {
            let item = NSItemProvider()
            item.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { deliver in
                reads.withLock { $0 += 1 }
                deliver(url.dataRepresentation, nil)
                return nil
            }
            return item
        }
        let valid = provider(expected)
        let another = provider(URL(fileURLWithPath: "/Demo B" + suffix))
        let other = provider(URL(fileURLWithPath: android ? "/ios.app" : "/android.apk"))
        let invalid = provider(URL(fileURLWithPath: "/notes.txt"))
        let text = NSItemProvider(item: "text" as NSString, typeIdentifier: UTType.plainText.identifier)
        var forwarded: [URL] = []
        var messages: [String] = []
        model.onDropAppBundle = { url, _ in forwarded.append(url) }
        model.onShowToast = { messages.append($0) }
        #expect(!view.handleAppDrop(providers: []))
        #expect(!view.handleAppDrop(providers: [text]))
        #expect(messages.isEmpty)
        for pair in [[valid, another], [valid, other], [other, valid], [valid, invalid], [valid, text]] {
            messages.removeAll()
            #expect(!view.handleAppDrop(providers: pair))
            #expect(messages == [L10n.format("simulator.apps.dropMultiple", suffix)])
        }
        #expect(reads.withLock { $0 } == 0)
        #expect(forwarded.isEmpty)

        messages.removeAll()
        #expect(view.handleAppDrop(providers: [valid]))
        for _ in 0..<100 where forwarded.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reads.withLock { $0 } == 1)
        #expect(forwarded == [expected])
        #expect(messages.isEmpty)
    }

    @Test(arguments: [true, false])
    func delayedProviderDelivery(android: Bool) throws {
        let model = SimulatorSidebarModel()
        let device = android
            ? CortaIPCDevice(udid: "android:Test", name: "Test", runtime: "35", state: "Booted", platform: "android")
            : first
        model.device = device
        let target = try #require(model.actionTarget)
        let apk = URL(fileURLWithPath: "/demo.APK")
        var installs: [URL] = []
        var messages: [String] = []
        model.onDropAppBundle = { url, received in
            #expect(target == received)
            installs.append(url)
        }
        model.onShowToast = { messages.append($0) }
        model.receiveAppDrop(nil, target: target)
        model.receiveAppDrop(Data([0xff]), target: target)
        model.receiveAppDrop((android ? file : apk).dataRepresentation, target: target)
        #expect(installs.isEmpty)
        #expect(messages.count == 3)
        #expect(messages.allSatisfy { $0.contains(android ? ".apk" : ".app") })
        let payload = (android ? apk : file).dataRepresentation
        model.receiveAppDrop(payload, target: target)
        model.device = second
        model.receiveAppDrop(payload, target: target)
        model.device = device
        model.receiveAppDrop(payload, target: target)
        model.receiveAppDrop(nil, target: target)
        #expect(installs == [android ? apk : file])
        #expect(messages.count == 3)
    }
}

extension SimulatorActionTests {
    @Test func installedAPKDoesNotOfferCLIArguments() async throws {
        let error = CortaIPCError(code: "INSTALLED_PACKAGE_UNKNOWN", message: "Pass --bundle-id")
        let issue = SimulatorIssue(error, context: .apps)
        #expect(issue.installedWithoutLaunch)
        #expect(issue.summary == L10n.text("simulator.apps.android.installedPackageUnknown"))
        #expect(!issue.summary.contains("--bundle-id"))
        #expect(issue.details == nil)
        let sidebar = SimulatorSidebarViewController()
        sidebar.model.device = CortaIPCDevice(
            udid: "android:Test", name: "Test", runtime: "35", state: "Booted", platform: "android")
        let target = try #require(sidebar.model.actionTarget)
        await sidebar.installAndLaunchDroppedApp(URL(fileURLWithPath: "/demo.apk"), target: target) { _ in
            throw error
        }
        #expect(sidebar.model.hidError == issue.summary)
        #expect(sidebar.model.bundleId == nil)
        #expect(sidebar.model.toastMessage == nil)
    }

    @Test func localizedDiagnosticsKeepTheRecoveryPathUntilDismissed() {
        let diagnostic = "Recovery location: /tmp/" + String(repeating: "long/", count: 50) + "capture.mov"
        let model = SimulatorSidebarModel()
        for (code, key) in [("RECORD_EXPORT_FAILED", "export"), ("ADB_LOCATION_FAILED", "location"),
                            ("ANDROID_SDK_MISSING", "sdk"), ("NO_BOOTED_DEVICE", "device")] {
            let error = CortaIPCError(code: code, message: diagnostic)
            model.showIssue(SimulatorIssue(error, context: .record))
            #expect(model.hidError == L10n.text("simulator.error." + key))
            #expect(model.actionIssue?.details == diagnostic)
            model.hidError = nil
            #expect(model.actionIssue == nil)
        }
    }
}

extension SimulatorActionTests {
    @Test func sameNameReplacementExpiresSelectionAndLateDrops() throws {
        let name = UUID().uuidString
        let device = CortaIPCDevice(
            udid: "android:" + name, name: "Twin", runtime: "35", state: "Booted", platform: "android")
        let model = SimulatorSidebarModel()
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "first" }
        defer {
            model.device = nil
            AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = nil }
        }
        model.device = device
        let original = try #require(model.actionTarget)
        model.device = device
        #expect(model.selectionEpoch == original.epoch)
        #expect(model.matchesSelectionEpoch(original.epoch))
        let payload = URL(fileURLWithPath: "/fixture.apk").dataRepresentation
        var received: [SimulatorActionTarget] = []
        model.onDropAppBundle = { _, target in received.append(target) }
        AndroidEmulatorManager.serialByAVDCache.withLock { $0[name] = "second" }
        #expect(!model.matchesSelectionEpoch(original.epoch))
        model.receiveAppDrop(payload, target: original)
        model.device = device
        let replacement = try #require(model.actionTarget)
        #expect(replacement.epoch != original.epoch)
        #expect(model.matchesSelectionEpoch(replacement.epoch))
        model.receiveAppDrop(payload, target: original)
        model.receiveAppDrop(payload, target: replacement)
        model.invalidateActions()
        model.receiveAppDrop(payload, target: replacement)
        #expect(received == [replacement])
        model.device?.state = "Shutdown"
        model.device = device
        #expect(model.selectionEpoch != replacement.epoch)
    }
}

extension SimulatorActionTests {
    @Test func stoppingSidebarRejectsPendingAPKAndStopsOnlyItsOwnStartup() throws {
        let sidebar = SimulatorSidebarViewController()
        let recordings = SimulatorRecordings()
        let id = "android:" + UUID().uuidString
        sidebar.model.device = CortaIPCDevice(
            udid: id, name: "Twin", runtime: "35", state: "Booted", platform: "android")
        defer { sidebar.model.device = nil }
        sidebar.model.recordings = recordings
        let target = try #require(sidebar.model.actionTarget)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pending = try recordings.reserve(id, owner: sidebar.recordingOwner, destination: destination)
        defer { recordings.abandonStartup(pending, id: id) }
        let other = try recordings.reserve(id + "-other", owner: "ui:other", destination: destination)
        defer { recordings.abandonStartup(other, id: id + "-other") }
        sidebar.model.onDropAppBundle = { _, _ in Issue.record("Delivered APK after close") }
        sidebar.model.onShowToast = { _ in Issue.record("Published a stale drop error") }
        sidebar.stop()
        sidebar.model.receiveAppDrop(URL(fileURLWithPath: "/fixture.apk").dataRepresentation, target: target)
        sidebar.model.receiveAppDrop(nil, target: target)
        #expect(pending.stopRequested)
        #expect(!other.stopRequested)
    }
}
