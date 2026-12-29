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
import Sparkle
import Testing

@testable import Corta

@MainActor
struct V2UpdateRecoveryTests {
    private enum Event: Equatable {
        case automatic(Bool), start, check
    }

    @MainActor
    private final class Backend: UpdateController.Backend {
        private(set) var events: [Event] = []
        var automaticallyChecksForUpdates = true {
            didSet { events.append(.automatic(automaticallyChecksForUpdates)) }
        }
        var canCheckForUpdates = true {
            didSet { onCanCheckForUpdatesChange?() }
        }
        var onCanCheckForUpdatesChange: (@MainActor () -> Void)?
        var onUpdateCycleFinished: (@MainActor (Error?) -> Void)?
        var startError: Error?

        func start() throws {
            events.append(.start)
            if let startError { throw startError }
        }

        func checkForUpdates(_ sender: Any?) {
            events.append(.check)
            canCheckForUpdates = false
        }
    }

    @Test("A busy backend rejects repeated checks and retries until it signals availability")
    func retryWaitsForAvailability() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        try Data("update-auto-check = false\n".utf8).write(to: file)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let backend = Backend()
        let controller = UpdateController(buildType: .release, store: store) { backend }

        controller.checkForUpdates(nil)
        controller.checkForUpdates(nil)
        controller.recover()
        #expect(controller.availabilityState == .temporarilyUnavailable)
        #expect(backend.events == [.automatic(false), .start, .check])

        // A matching number in another domain is still a real cycle error.
        let error = NSError(domain: "fixture", code: Int(SUError.noUpdateError.rawValue))
        backend.onUpdateCycleFinished?(error)
        controller.recover()
        #expect(controller.availabilityState == .updaterError(message: error.localizedDescription, canRetry: true))
        #expect(backend.events == [.automatic(false), .start, .check])

        backend.canCheckForUpdates = true
        controller.recover()
        controller.recover()
        #expect(controller.availabilityState == .temporarilyUnavailable)
        backend.onUpdateCycleFinished?(nil)
        #expect(controller.availabilityState == .temporarilyUnavailable)
        backend.canCheckForUpdates = true
        #expect(controller.availabilityState == .ready)
        #expect(backend.events == [.automatic(false), .start, .check, .check])
    }

    @Test func finishingACycleRevealsAnUnresolvedConfigurationUntilRecovery() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        try Data("update-auto-check = true\n".utf8).write(to: file)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let backend = Backend()
        let controller = UpdateController(buildType: .release, store: store) { backend }
        controller.checkForUpdates(nil)
        try Data([0xFF]).write(to: file)
        store.reload()
        let failure = try #require(store.readError)
        let error = POSIXError(.EIO)
        backend.onUpdateCycleFinished?(error)
        backend.canCheckForUpdates = true
        #expect(controller.availabilityState == .updaterError(message: error.localizedDescription, canRetry: true))

        backend.onUpdateCycleFinished?(nil)
        #expect(controller.availabilityState == .configurationLoadFailed(reason: failure.localizedDescription))
        try Data("update-auto-check = false\n".utf8).write(to: file)
        controller.recover()
        #expect(controller.availabilityState == .ready)
        #expect(!backend.automaticallyChecksForUpdates)
        #expect(backend.events == [.automatic(true), .start, .check, .automatic(false)])
    }

    // The backend exposes cycle completion only. Sparkle owns the actual
    // Skip This Version decision and its persistence across launches.
    @Test("A benign completion clears an earlier error without starting another check", arguments: [
        Int(SUError.noUpdateError.rawValue), Int(SUError.installationCanceledError.rawValue),
    ])
    func benignCompletionClearsFailure(_ code: Int) throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(fileURL: root.appendingPathComponent("config"), retryDelay: 60)
        let backend = Backend()
        let controller = UpdateController(buildType: .release, store: store) { backend }
        let error = POSIXError(.EIO)
        backend.onUpdateCycleFinished?(error)
        try #require(controller.availabilityState == .updaterError(message: error.localizedDescription, canRetry: true))

        backend.onUpdateCycleFinished?(NSError(domain: SUSparkleErrorDomain, code: code))
        #expect(controller.availabilityState == .ready)
        controller.recover()
        #expect(backend.events == [.automatic(true), .start])
    }

    @Test("A manual check during a read failure starts with automatic checks off and follows recovery once")
    func manualCheckDuringReadFailure() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        let invalid = Data([0xFF])
        try invalid.write(to: file)
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let backend = Backend()
        let controller = UpdateController(buildType: .release, store: store) { backend }
        controller.recover()
        #expect(backend.events.isEmpty)
        controller.checkForUpdates(nil)
        controller.checkForUpdates(nil)
        backend.onUpdateCycleFinished?(nil)
        backend.canCheckForUpdates = true
        let failure = try #require(store.readError)
        #expect(controller.availabilityState == .configurationLoadFailed(reason: failure.localizedDescription))
        #expect(backend.events == [.automatic(false), .start, .check])

        let enabled = Data("update-auto-check = true\n".utf8)
        try enabled.write(to: file)
        controller.recover()
        #expect(controller.availabilityState == .ready)
        try invalid.write(to: file)
        store.reload()
        store.reload()
        #expect(!store.hasResolvedConfiguration)
        #expect(backend.events == [.automatic(false), .start, .check, .automatic(true), .automatic(false)])

        try enabled.write(to: file)
        controller.recover()
        store.reload()
        #expect(controller.availabilityState == .ready)
        #expect(backend.events == [
            .automatic(false), .start, .check, .automatic(true), .automatic(false), .automatic(true),
        ])
    }

    @Test("Unrelated settings changes cannot restart a failed updater or replay its preference on retry")
    func startupRequiresExplicitRetry() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        let backend = Backend()
        backend.startError = POSIXError(.EIO)
        let controller = UpdateController(buildType: .release, store: store) { backend }
        backend.startError = nil
        try Data("restore-windows = false\n".utf8).write(to: file)
        store.reload()
        try #require(!store.configuration.restoreWindows)
        #expect(backend.events == [.automatic(true), .start])

        controller.recover()
        #expect(backend.events == [.automatic(true), .start, .start, .check])
        #expect(controller.availabilityState == .temporarilyUnavailable)
        backend.canCheckForUpdates = true
        backend.onUpdateCycleFinished?(nil)
        #expect(controller.availabilityState == .ready)
    }
}
