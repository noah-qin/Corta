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
import Sparkle
import Testing

@testable import Corta

@MainActor
struct SparkleUpdaterBackendTests {
    @Test("The unstarted Sparkle controller delivers cycle results through its registered weak delegate")
    func registeredDelegate() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(
            fileURL: root.appendingPathComponent("config"), readFile: { _ in .unreadable(POSIXError(.EIO)) },
            retryDelay: 60)
        let readError = try #require(store.readError)
        weak var observedBackend: SparkleUpdaterBackend?
        try autoreleasepool {
            let backend = SparkleUpdaterBackend()
            observedBackend = backend
            // Unresolved preferences keep Sparkle stopped. Never start it or request a check.
            let updates = UpdateController(buildType: .release, store: store) { backend }
            let paused = UpdateController.AvailabilityState.configurationLoadFailed(
                reason: readError.localizedDescription)
            #expect(!backend.canCheckForUpdates)
            #expect(updates.availabilityState == paused)
            #expect(updates.validateMenuItem(NSMenuItem(title: "", action: nil, keyEquivalent: "")))

            // Read the IBOutlet declared by SPUStandardUpdaterController.h.
            // Calling the backend directly would also pass with a nil delegate.
            let controller = backend.controller
            let delegate = try #require(controller.value(forKey: "updaterDelegate") as? any SPUUpdaterDelegate)
            #expect(delegate === backend)
            let failure = POSIXError(.ETIMEDOUT)
            delegate.updater?(controller.updater, didFinishUpdateCycleFor: .updatesInBackground, error: failure)
            #expect(updates.availabilityState == .updaterError(message: failure.localizedDescription, canRetry: true))
            delegate.updater?(controller.updater, didFinishUpdateCycleFor: .updates, error: nil)
            #expect(updates.availabilityState == paused)
        }
        #expect(observedBackend == nil)
    }
}
