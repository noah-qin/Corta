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

/// Sparkle's standard updater: the background check on
/// `SUScheduledCheckInterval` (`Sparkle-Info.plist`) and Check for
/// Updates…. Absent in the development build (D22), which the feed would
/// offer to replace with the release; the menu item is left out too.
@MainActor
final class UpdateController: NSObject {
    enum BuildType: Equatable {
        case development
        case release

        static var current: BuildType {
            AppPaths.isDevelopmentBuild ? .development : .release
        }
    }

    @MainActor
    protocol Backend: AnyObject {
        var automaticallyChecksForUpdates: Bool { get set }
        var canCheckForUpdates: Bool { get }
        func start() throws
        func checkForUpdates(_ sender: Any?)
        var onCanCheckForUpdatesChange: (@MainActor () -> Void)? { get set }
        var onUpdateCycleFinished: (@MainActor (Error?) -> Void)? { get set }
    }

    static let shared = UpdateController()

    private let buildType: BuildType
    private let store: ConfigurationStore
    private let backend: (any Backend)?
    private var isStarted = false
    private var observers: [NSObjectProtocol] = []

    static var isAvailable: Bool { shared.showsEntryPoints }
    var showsEntryPoints: Bool { buildType == .release }

    init(
        buildType: BuildType = .current,
        store: ConfigurationStore = .shared,
        makeBackend: () -> (any Backend)? = { SparkleUpdaterBackend() }
    ) {
        self.buildType = buildType
        self.store = store
        self.backend = buildType == .release ? makeBackend() : nil
        super.init()
        guard buildType == .release else { return }
        // Only start Sparkle and touch `automaticallyChecksForUpdates` once
        // the configuration file has actually resolved; writing fallback
        // default `true` during an unreadable first load enables background
        // checks against the user's preference.
        applyAutoCheckAndStartIfResolved()
        observers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAutoCheckAndStartIfResolved() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.writeStatusDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAutoCheckAndStartIfResolved() }
        })
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        guard showsEntryPoints, let backend else { return }
        if !isStarted {
            if store.hasResolvedConfiguration {
                backend.automaticallyChecksForUpdates = store.configuration.updateAutoCheck
            } else {
                backend.automaticallyChecksForUpdates = false
            }
            if (try? backend.start()) != nil {
                isStarted = true
            } else {
                return
            }
        }
        backend.checkForUpdates(sender)
    }

    /// `update-auto-check` gates only the background check, read live.
    private func applyAutoCheckAndStartIfResolved() {
        guard let backend else { return }
        guard store.hasResolvedConfiguration else {
            // Do not mutate Sparkle's persisted auto-check preference while
            // config state is unknown.
            if isStarted { backend.automaticallyChecksForUpdates = false }
            return
        }
        backend.automaticallyChecksForUpdates = store.configuration.updateAutoCheck
        if !isStarted {
            if (try? backend.start()) != nil {
                isStarted = true
            }
        }
    }
}

@MainActor
private final class SparkleUpdaterBackend: NSObject, UpdateController.Backend, SPUUpdaterDelegate {
    private let controller: SPUStandardUpdaterController
    private var observation: NSKeyValueObservation?
    var onCanCheckForUpdatesChange: (@MainActor () -> Void)?
    var onUpdateCycleFinished: (@MainActor (Error?) -> Void)?

    override init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        super.init()
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.onCanCheckForUpdatesChange?() }
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    func start() throws {
        try controller.updater.start()
    }

    func checkForUpdates(_ sender: Any?) {
        controller.checkForUpdates(sender)
    }

    nonisolated func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?
    ) {
        Task { @MainActor [weak self] in self?.onUpdateCycleFinished?(error) }
    }
}
