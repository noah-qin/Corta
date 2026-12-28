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
import Foundation
import Sparkle
import Testing

@testable import Corta

/// Tests update entry points across development and release build doubles
/// without accessing live update servers (UX31).
@MainActor
struct UpdateControllerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-upd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class FakeBackend: UpdateController.Backend {
        var automaticallyChecksForUpdates: Bool = true
        var canCheckForUpdates = true
        var startError: Error?
        var startCount = 0
        var checkCount = 0
        var onCanCheckForUpdatesChange: (@MainActor () -> Void)?
        var onUpdateCycleFinished: (@MainActor (Error?) -> Void)?

        func start() throws {
            startCount += 1
            if let startError { throw startError }
        }

        func checkForUpdates(_ sender: Any?) {
            checkCount += 1
        }
    }

    @Test("development build omits updater entry points and never constructs backend")
    func developmentBuildOmitsUpdater() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("config"), retryDelay: 60)
        var built = false
        let controller = UpdateController(buildType: .development, store: store) {
            built = true
            return FakeBackend()
        }
        #expect(!built)
        #expect(!controller.showsEntryPoints)
        #expect(controller.availabilityState == .intentionallyNotShown)
        let menu = AppDelegate().makeAppMenu(services: NSMenu(), updater: controller)
        #expect(menu.items.allSatisfy { $0.action != #selector(UpdateController.checkForUpdates(_:)) })
        let model = SettingsModel(store: store, updateController: controller)
        #expect(!model.showsUpdateSettings)
        #expect(model.updateStatus.kind == .none)
    }

    @Test("release build distinguishes ready, temporarily unavailable, config load failure, and updater errors")
    func releaseBuildDistinguishesAllStates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try "update-auto-check = false\n".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let fake = FakeBackend()
        let controller = UpdateController(buildType: .release, store: store) { fake }
        let model = SettingsModel(store: store, updateController: controller)
        let menu = AppDelegate().makeAppMenu(services: NSMenu(), updater: controller)
        let item = try #require(menu.items.first { $0.action == #selector(UpdateController.checkForUpdates(_:)) })

        #expect(controller.availabilityState == .ready)
        #expect(controller.validateMenuItem(item))
        #expect(item.toolTip == nil)
        #expect(model.showsUpdateSettings)
        #expect(model.updateStatus.kind == .none)

        // Temporarily unavailable (active check/session).
        fake.canCheckForUpdates = false
        fake.onCanCheckForUpdatesChange?()
        #expect(controller.availabilityState == .temporarilyUnavailable)
        #expect(!controller.validateMenuItem(item))
        #expect(item.toolTip == L10n.text("update.status.temporarilyUnavailable"))
        controller.checkForUpdates(nil)
        #expect(fake.checkCount == 0)
        #expect(model.updateStatus.kind == .adjusted)

        fake.canCheckForUpdates = true
        fake.onCanCheckForUpdatesChange?()
        #expect(controller.availabilityState == .ready)
        #expect(controller.validateMenuItem(item))

        // Benign Sparkle outcomes do not enter updaterError.
        fake.onUpdateCycleFinished?(NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        #expect(controller.availabilityState == .ready)
        fake.onUpdateCycleFinished?(
            NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationCanceledError.rawValue)))
        #expect(controller.availabilityState == .ready)

        // Real cycle error surfaces tooltip + Retry and recovers on success.
        fake.onUpdateCycleFinished?(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        if case .updaterError(_, let canRetry) = controller.availabilityState {
            #expect(canRetry)
        } else {
            Issue.record("expected .updaterError")
        }
        #expect(model.updateStatus.kind == .failed)
        #expect(model.updateStatus.actionTitle == L10n.text("settings.status.retry"))
        fake.onUpdateCycleFinished?(nil)
        #expect(controller.availabilityState == .ready)
        #expect(model.updateStatus.kind == .none)
    }

    @Test("config load failure pauses auto-check and recovers cleanly when file becomes readable")
    func configLoadFailureAndRecovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        try Data([0xFF, 0xFE]).write(to: file)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let fake = FakeBackend()
        let controller = UpdateController(buildType: .release, store: store) { fake }
        let model = SettingsModel(store: store, updateController: controller)

        if case .configurationLoadFailed = controller.availabilityState {
            // Expected
        } else {
            Issue.record("expected .configurationLoadFailed")
        }
        #expect(model.updateStatus.kind == .failed)
        #expect(model.updateStatus.actionTitle == L10n.text("settings.status.retry"))

        try Data().write(to: file)
        model.retryUpdateRecovery()
        #expect(controller.availabilityState == .ready)
        #expect(fake.automaticallyChecksForUpdates)
        #expect(model.updateStatus.kind == .none)
    }

    @Test("startup error can be retried and recovered")
    func startupErrorRetryRecovers() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("config"), retryDelay: 60)
        let fake = FakeBackend()
        fake.startError = NSError(domain: SUSparkleErrorDomain, code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Updater failed to start",
        ])
        let controller = UpdateController(buildType: .release, store: store) { fake }
        if case .updaterError = controller.availabilityState {
            // Expected
        } else {
            Issue.record("expected .updaterError on start failure")
        }
        fake.startError = nil
        controller.recover()
        #expect(controller.availabilityState == .ready)
        #expect(fake.checkCount == 1)
    }
}
