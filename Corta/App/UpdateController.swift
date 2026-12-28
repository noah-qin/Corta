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
final class UpdateController: NSObject, NSMenuItemValidation {
    enum BuildType: Equatable {
        case development
        case release

        static var current: BuildType {
            AppPaths.isDevelopmentBuild ? .development : .release
        }
    }

    enum AvailabilityState: Equatable {
        case intentionallyNotShown
        case ready
        case temporarilyUnavailable
        case configurationLoadFailed(reason: String)
        case updaterError(message: String, canRetry: Bool)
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
    static let stateDidChange = Notification.Name("dev.noahqin.Corta.updateStateDidChange")

    private let buildType: BuildType
    private let store: ConfigurationStore
    private let backend: (any Backend)?
    private var isStarted = false
    private var appliedAutoCheck: Bool?
    private var startupError: Error?
    private var lastCycleError: Error?
    private var observers: [NSObjectProtocol] = []

    private(set) var availabilityState: AvailabilityState = .intentionallyNotShown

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
        guard buildType == .release else {
            availabilityState = .intentionallyNotShown
            return
        }
        backend?.onCanCheckForUpdatesChange = { [weak self] in
            self?.refreshState()
        }
        backend?.onUpdateCycleFinished = { [weak self] error in
            self?.handleUpdateCycleFinished(error)
        }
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

    static func isBenignSparkleError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == SUSparkleErrorDomain else { return false }
        return nsError.code == Int(SUError.noUpdateError.rawValue)
            || nsError.code == Int(SUError.installationCanceledError.rawValue)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.title = L10n.text("menu.checkForUpdates")
        switch availabilityState {
        case .intentionallyNotShown:
            menuItem.isHidden = true
            menuItem.toolTip = nil
            return false
        case .ready:
            menuItem.isHidden = false
            menuItem.toolTip = nil
            return true
        case .temporarilyUnavailable:
            menuItem.isHidden = false
            menuItem.toolTip = L10n.text("update.status.temporarilyUnavailable")
            return false
        case .configurationLoadFailed:
            menuItem.isHidden = false
            menuItem.toolTip = L10n.text("update.status.configLoadFailed")
            // Sparkle first enables checks on start. A manual check can
            // start it with automatic checks paused until preferences load.
            guard let backend else { return false }
            return !isStarted || backend.canCheckForUpdates
        case .updaterError(let message, let canRetry):
            menuItem.isHidden = false
            menuItem.toolTip = L10n.format("update.status.error", message)
            return canRetry
        }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        guard showsEntryPoints, let backend else { return }
        if !isStarted {
            guard startBackend(backend) else { return }
        }
        guard backend.canCheckForUpdates else {
            refreshState()
            return
        }
        lastCycleError = nil
        refreshState()
        backend.checkForUpdates(sender)
    }

    func recover() {
        guard showsEntryPoints else { return }
        switch availabilityState {
        case .configurationLoadFailed:
            store.reload()
            applyAutoCheckAndStartIfResolved()
        case .updaterError:
            checkForUpdates(nil)
        case .intentionallyNotShown, .ready, .temporarilyUnavailable:
            refreshState()
        }
    }

    private func applyAutomaticChecks(_ enabled: Bool, to backend: any Backend) {
        guard appliedAutoCheck != enabled else { return }
        appliedAutoCheck = enabled
        backend.automaticallyChecksForUpdates = enabled
    }

    private func startBackend(_ backend: any Backend) -> Bool {
        applyAutomaticChecks(store.hasResolvedConfiguration && store.configuration.updateAutoCheck, to: backend)
        do {
            try backend.start()
            isStarted = true
            startupError = nil
            refreshState()
            return true
        } catch {
            startupError = error
            refreshState()
            return false
        }
    }

    private func handleUpdateCycleFinished(_ error: Error?) {
        if let error, !Self.isBenignSparkleError(error) {
            lastCycleError = error
        } else {
            lastCycleError = nil
        }
        refreshState()
    }

    /// `update-auto-check` gates only the background check, read live.
    private func applyAutoCheckAndStartIfResolved() {
        guard let backend else { return }
        guard store.hasResolvedConfiguration else {
            if isStarted { applyAutomaticChecks(false, to: backend) }
            refreshState()
            return
        }
        if isStarted {
            applyAutomaticChecks(store.configuration.updateAutoCheck, to: backend)
        } else if startupError == nil {
            _ = startBackend(backend)
        }
        refreshState()
    }

    private func refreshState() {
        let next = computedState()
        guard next != availabilityState else { return }
        availabilityState = next
        NotificationCenter.default.post(name: Self.stateDidChange, object: self)
    }

    private func computedState() -> AvailabilityState {
        guard buildType == .release else { return .intentionallyNotShown }
        if let error = startupError {
            return .updaterError(message: error.localizedDescription, canRetry: true)
        }
        if let error = lastCycleError {
            return .updaterError(message: error.localizedDescription, canRetry: true)
        }
        if let readError = store.readError {
            return .configurationLoadFailed(reason: readError.localizedDescription)
        }
        if let backend, !backend.canCheckForUpdates {
            return .temporarilyUnavailable
        }
        return .ready
    }
}

@MainActor
final class SparkleUpdaterBackend: NSObject, UpdateController.Backend, SPUUpdaterDelegate {
    // Sparkle takes a weak delegate at construction, after super.init().
    private(set) lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    private var observation: NSKeyValueObservation?
    var onCanCheckForUpdatesChange: (@MainActor () -> Void)?
    var onUpdateCycleFinished: (@MainActor (Error?) -> Void)?

    override init() {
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

    func updater(
        _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?
    ) {
        onUpdateCycleFinished?(error)
    }
}
