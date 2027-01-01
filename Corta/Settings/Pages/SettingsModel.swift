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
import CoreText
import Observation

/// The settings page's state, as a `SettingsView` binds to it.
///
/// Every field is populated from `ConfigurationStore.shared.configuration`
/// by `refresh()`. Ordinary changes go through the async write queue in
/// `ConfigurationStore` and refresh on completion so a value the
/// store clamped (or refused) reflects back into the field exactly like the
/// AppKit page's `commit()`/`populate()` round trip did, and an edit made in
/// `$EDITOR` while this window is open moves the controls the same way.
/// Unlike that page's one `commit()` for every control, each field here
/// writes on its own — a toggle or picker on change, a numeric or text
/// field on commit — and per-field validation is what that shape wants.
@MainActor
@Observable
@dynamicMemberLookup
final class SettingsModel {
    // MARK: - Config mirror

    /// Bumped per font load, so a slower earlier load cannot land last.
    private var fontLoadGeneration = 0

    /// The store's configuration as of the last `refresh()`. Controls read
    /// through it (`model.copyOnSelect` is `configuration.copyOnSelect`) and
    /// write through `set` or a setter below — never into it directly.
    private(set) var configuration = Configuration()

    subscript<Value>(dynamicMember path: KeyPath<Configuration, Value>) -> Value {
        configuration[keyPath: path]
    }

    /// The bell modes in the order the picker lists them.
    static let bellModes: [BellMode] = [.visual, .audible, .muted]

    /// The themes the picker currently lists, in `Theme.all(in:)`'s order —
    /// rebuilt on every `refresh()`, since the config file can define,
    /// rename or remove a theme while this window is open.
    var listedThemes: [Theme] = []

    /// The families the font picker lists, from `MonospacedFontCatalog` —
    /// empty until `loadFonts()` has measured them off the main thread.
    private(set) var availableFonts: [MonospacedFontCatalog.Entry] = []

    /// The families the CJK font picker lists (`MonospacedFontCatalog.cjkEntries`),
    /// loaded with `availableFonts`.
    private(set) var availableCJKFonts: [MonospacedFontCatalog.Entry] = []

    /// Why the configured CJK family is not the one drawn, or empty: the
    /// cascade skips one that is not installed or has no CJK, and says so
    /// here rather than silently. Stored, like `fontStatus`, so a body
    /// evaluation never measures a font.
    private(set) var cjkFontNotice = ""

    /// Where the chosen font comes from, and whether it brings its own CJK
    /// design — shown under the picker. Empty while `fontStatus` reports a
    /// fallback, which says more.
    private(set) var fontDetail = ""

    // MARK: - Status rows

    var saveStatus = RowStatus()
    var fontStatus = RowStatus()
    var shellIntegrationStatus = RowStatus()
    var isCheckingShellIntegration = false
    /// What the row's Retry button repeats: the action that failed or did
    /// not finish in time. Nil while the row offers its ordinary action.
    var shellIntegrationRetry: (@Sendable (ShellIntegration) -> [String])?
    let historyClear = HistoryClearConfirmation()
    var directoryHistoryStatus = RowStatus()
    var recentHostsStatus = RowStatus()
    var droppedCopiesStatus = RowStatus()
    var droppedTask: Task<Void, Never>?
    var remoteTask: Task<Void, Never>?
    var remoteStore: RemoteEditStore?
    var remoteInventory: RemoteEditStore.Inventory?
    var remoteMeasuring = false
    var remoteCleaning = false
    var remoteResult: RemoteEditStore.Removed?
    var dropRoots = [FileDropStorage.root, FileDropStorage.dragRoot]
    var notificationPermissionNotice = RowStatus()
    var aiRuleStatuses: [AIAgentKind: AIRuleStatus] = [:]
    var isCheckingAIRules = false
    var aiRulesNotice = RowStatus()
    var simulatorSocketRunning = false
    var simulatorCLIBundled = false
    private(set) var canUndoTerminalImport = false
    var updateStatus = RowStatus()
    var showsUpdateSettings: Bool { updateController.showsEntryPoints }

    private let store: ConfigurationStore
    private(set) var hasInvalidFontWeight = false
    private(set) var unavailableThemeBases: [String: String] = [:]
    private var editFeedback: Task<Void, Never>?
    private let updateController: UpdateController
    private var clearTask: Task<Void, Never>?
    private var notificationObservers: [NSObjectProtocol] = []

    /// What `previewFont` was built for, so a change to any other setting
    /// does not rebuild the face.
    private var previewedFont: (size: Double, style: FontStyle)?

    /// The family `fontStatus` was resolved for. Resolving measures four
    /// faces across printable ASCII (`MonospacedFontCatalog.isUsable`), so
    /// it is redone only when the family or the installed fonts change.
    private var resolvedFontFamily: String?

    init(store: ConfigurationStore = .shared, updateController: UpdateController = .shared) {
        self.store = store
        self.updateController = updateController
        observeConfigurationText()
        refresh()
        if store.lastWriteError != nil { reportWriteFailure() }
        followsSystemDark = AppearanceController.shared.isDark
        refreshExternalState()
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: AppearanceController.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followsSystemDark = AppearanceController.shared.isDark }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.storeDidChange() }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.writeStatusDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWriteStatusChanged() }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: TaskNotifier.permissionDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshNotificationPermissionNotice() }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: NSFont.fontSetChangedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.fontsDidChange() }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: TerminalSettingsMigration.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.canUndoTerminalImport = TerminalSettingsMigration.shared.canUndo
            }
        })
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UpdateController.stateDidChange, object: updateController, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUpdateStatus() }
        })
        canUndoTerminalImport = TerminalSettingsMigration.shared.canUndo
        refreshUpdateStatus()
    }

    private func observeConfigurationText() {
        // Correcting an invalid base to Corta changes the text but can
        // leave both resolved palettes identical.
        unavailableThemeBases = Configuration.unavailableThemeBases(in: store.syncedText ?? "")
        hasInvalidFontWeight = store.unknownKeys.contains { $0.0 == "font-weight" }
        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: ConfigurationStore.textRevisionDidChange, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.unavailableThemeBases = Configuration.unavailableThemeBases(in: self.store.syncedText ?? "")
            }
            // The revision precedes parsing. Read the rejected keys after apply
            // finishes, even if the effective weight stayed regular.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasInvalidFontWeight = self.store.unknownKeys.contains { $0.0 == "font-weight" }
            }
        })
    }

    isolated deinit {
        droppedTask?.cancel()
        remoteTask?.cancel()
        clearTask?.cancel()
        for observer in notificationObservers { NotificationCenter.default.removeObserver(observer) }
    }

    /// The file may not exist until something writes it, and System Settings
    /// can have flipped notification permission since this window was last
    /// open — both are re-read on every open rather than cached. Called
    /// once per open, from `SettingsWindowController.show`. An existing file
    /// is not rewritten: opening the window is not a change.
    func windowWillShow() {
        if !store.createIfMissing() { reportWriteFailure() }
        TaskNotifier.refreshPermission()
        refresh()
        refreshExternalState()
    }

    private func storeDidChange() {
        // `commit` refreshes directly, and the store's `didChange` for that
        // same write arrives here too: without this the page refreshed twice
        // per control change. An external edit differs and still refreshes.
        guard !store.isDraining, store.configuration != configuration else { return }
        refresh()
    }

    /// Mirrors the store: every config field, and the rows derived from
    /// them. Not the rows whose truth is elsewhere on disk — see
    /// `refreshExternalState`.
    func refresh() {
        display(store.configuration)
    }

    private func display(_ configuration: Configuration) {
        self.configuration = configuration
        canUndoTerminalImport = TerminalSettingsMigration.shared.canUndo
        listedThemes = Theme.all(in: configuration)
        previewTheme = Theme.selected(in: configuration)
        if previewedFont?.size != configuration.fontSize || previewedFont?.style != FontStyle(configuration) {
            refreshPreviewFont()
        }
        if configuration.fontFamily != resolvedFontFamily { refreshFontStatus() }
        refreshCJKFontNotice()
        refreshNotificationPermissionNotice()
        refreshUpdateStatus()
    }

    func refreshUpdateStatus() {
        switch updateController.availabilityState {
        case .intentionallyNotShown, .ready:
            updateStatus = RowStatus()
        case .temporarilyUnavailable:
            updateStatus = RowStatus(
                kind: .adjusted, message: L10n.text("update.status.temporarilyUnavailable"))
        case .configurationLoadFailed:
            updateStatus = RowStatus(
                kind: .failed, message: L10n.text("update.status.configLoadFailed"),
                actionTitle: L10n.text("settings.status.retry"))
        case .updaterError(let message, let canRetry):
            updateStatus = RowStatus(
                kind: .failed, message: L10n.format("update.status.error", message),
                actionTitle: canRetry ? L10n.text("settings.status.retry") : nil)
        }
    }

    func retryUpdateRecovery() {
        updateController.recover()
        refresh()
    }

    private func refreshPreviewFont() {
        let style = FontStyle(configuration)
        previewedFont = (configuration.fontSize, style)
        preview = FontPreview(font: style.font(ofSize: configuration.fontSize), options: style.options)
    }

    /// The rows whose ground truth is a file this page does not own —
    /// `~/.zshrc`, the directory history and the recent hosts. Read on open
    /// and on demand, not on every keystroke: a control change writes the
    /// config file, and nothing about that moves any of these.
    func refreshExternalState() {
        refreshShellIntegrationStatus()
        refreshDirectoryHistoryStatus()
        refreshRecentHostsStatus()
        refreshDroppedCopiesStatus()
        refreshSimulatorState()
    }

    // MARK: - Derived display

    /// Explicit selection drives the preview immediately; AppKit appearance
    /// propagation and configuration notifications may arrive later.
    var previewIsDark: Bool {
        switch configuration.appearance {
        case .light: false
        case .dark: true
        case .auto: followsSystemDark
        }
    }
    private(set) var followsSystemDark = false

    /// Store the preview because computing its font on every access re-resolved
    /// the face — the same measurement `refreshFontStatus` does — on every
    /// body evaluation, and the body is evaluated after every control
    /// change.
    private(set) var previewTheme: Theme = .corta
    private(set) var preview = FontPreview(font: TerminalFont.primary(ofSize: 12), options: TextOptions())
    var previewFont: CTFont { preview.font }

    var pathLabel: String { store.fileURL.path }
}

extension SettingsModel {
    /// Written only if the file itself would accept it (`agent-processes`).
    /// Names between 33 and 80 UTF-8 bytes are saved without truncation, with
    /// an explicit warning about macOS's 32-byte `proc_name` limit.
    func setAgentProcesses(_ value: String) {
        commit { configuration in
            let validation = Configuration.validateAgentProcesses(value)
            if case .valid(let names, _) = validation { configuration.agentProcesses = names }
            return validation.saveStatusMessage
        }
    }
}

// MARK: - System entry points

extension SettingsModel {
    func setNotificationThreshold(_ value: Double) {
        set(\.notificationThreshold, value, clampedTo: Configuration.notificationThresholdRange,
            label: L10n.text("settings.label.longerThan"))
    }

    /// A field written as given.
    func set<Value>(_ path: WritableKeyPath<Configuration, Value>, _ value: Value) {
        commit { $0[keyPath: path] = value; return nil }
    }

    /// One appearance's theme; the other keeps its own.
    func setTheme(_ name: String, dark: Bool) {
        commit { $0.setTheme(name, dark: dark); return nil }
    }

    /// A numeric field the file clamps: the nearest value in `range` is
    /// written, and the page says so.
    func set<Value: Comparable & CustomStringConvertible>(
        _ path: WritableKeyPath<Configuration, Value>, _ value: Value,
        clampedTo range: ClosedRange<Value>, label: String
    ) {
        commit { configuration in
            let (clamped, message) = Self.clamp(value, range.lowerBound, range.upperBound, label: label)
            configuration[keyPath: path] = clamped
            return message
        }
    }

    /// Preview the control immediately. Only the queue can acknowledge persistence.
    func commit(_ mutate: @escaping (inout Configuration) -> String?) {
        var preview = configuration
        let message = mutate(&preview)
        if preview == configuration, let message {
            setSaveStatus(RowStatus(kind: .adjusted, message: message))
            return
        }
        let window = NSApp?.keyWindow
        let undo = window?.identifier?.rawValue == "Corta.Settings" ? window?.undoManager : nil
        store.enqueueUpdate(undoManager: undo) { _ = mutate(&$0) }
        if store.isDraining {
            display(preview)
            if let message {
                setSaveStatus(RowStatus(kind: .adjusted, message: message))
            } else {
                setSaveStatus(RowStatus())
            }
        }
        observeCompletion(message: message)
    }

    func waitForPendingEdits() async {
        await editFeedback?.value
    }

    private func observeCompletion(message: String? = nil) {
        editFeedback?.cancel()
        editFeedback = Task { [weak self, store] in
            await store.waitForIdle()
            guard !Task.isCancelled, let self else { return }
            self.refresh()
            if store.lastWriteError != nil || store.hasPendingEdits {
                self.reportWriteFailure()
            } else if let message {
                self.setSaveStatus(RowStatus(kind: .adjusted, message: message))
            } else {
                self.setSaveStatus(RowStatus(kind: .saved, message: L10n.text("settings.status.saved")))
            }
        }
    }

    /// The preset editor closes only when the write actually succeeds.
    func commitPreset(_ mutate: @escaping (inout Configuration) -> String?) -> Bool {
        var message: String?
        let saved = store.update(retainFailedEdit: false) { configuration in
            message = mutate(&configuration)
        }
        refresh()
        if !saved {
            reportWriteFailure()
        } else if let message {
            setSaveStatus(RowStatus(kind: .adjusted, message: message))
        } else {
            setSaveStatus(RowStatus(kind: .saved, message: L10n.text("settings.status.saved")))
        }
        return saved
    }

    /// A success or a clamp clears itself after a few seconds — it is a
    /// confirmation, not a condition. A failure stays: it describes a state
    /// the file is still in, and it carries the only action that can fix it.
    private func setSaveStatus(_ status: RowStatus) {
        clearTask?.cancel()
        saveStatus = status
        guard status.kind == .saved || status.kind == .adjusted else { return }
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.saveStatus = RowStatus()
        }
    }

    /// A queued edit stays available for explicit retry or cancellation.
    private func reportWriteFailure() {
        clearTask?.cancel()
        let canCancel = store.hasPendingEdits || store.hasConflict
        saveStatus = RowStatus(
            kind: .failed,
            message: store.writeFailureMessage,
            actionTitle: L10n.text("settings.status.retry"),
            secondaryActionTitle: canCancel ? L10n.text("common.cancel") : nil)
    }

    func retryWrite() {
        if store.hasPendingEdits {
            if store.retryPendingEdits() { observeCompletion() }
        } else if store.write() {
            setSaveStatus(RowStatus(kind: .saved, message: L10n.text("settings.status.saved")))
        } else {
            reportWriteFailure()
        }
    }

    func cancelPendingWrite() {
        editFeedback?.cancel()
        store.cancelPendingEdits()
        refresh()
        saveStatus = RowStatus()
    }

    /// The store's write status changed from somewhere other than this page —
    /// an external edit that could not be re-serialised, or a retry that
    /// succeeded. Reflect it rather than leaving a stale failure on screen.
    private func handleWriteStatusChanged() {
        if store.lastWriteError != nil {
            reportWriteFailure()
        } else if saveStatus.kind == .failed {
            saveStatus = RowStatus()
        }
    }

    /// Writes first and only reveals what it managed to write. Revealing a
    /// path whose write just failed points Finder at a file that does not
    /// say what the page says — or at no file at all on a first launch.
    func revealConfigFile() {
        // An unreadable file is shown as it is: opening it to fix it is the
        // remedy, and a write is refused until it reads again.
        if store.readError != nil {
            NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
            return
        }
        guard store.write() else {
            reportWriteFailure()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
    }

    // MARK: - Font

    func loadFonts() async {
        await loadFonts(
            monospaced: { await MonospacedFontCatalog.loadEntries() },
            cjk: { await MonospacedFontCatalog.loadCJKEntries() })
    }

    func loadFonts(
        monospaced: @Sendable () async -> [MonospacedFontCatalog.Entry],
        cjk: @Sendable () async -> [MonospacedFontCatalog.Entry]
    ) async {
        fontLoadGeneration &+= 1
        let generation = fontLoadGeneration
        async let primary = monospaced()
        async let fallback = cjk()
        let result = await (primary, fallback)
        guard !Task.isCancelled, generation == fontLoadGeneration else { return }
        (availableFonts, availableCJKFonts) = result
    }

    /// Empty while fallback is off: no CJK font is used then, chosen or not.
    private func refreshCJKFontNotice() {
        let family = configuration.cjkFontFamily
        guard configuration.fontFallback, family != Configuration.automaticCJKFontFamily,
            !MonospacedFontCatalog.isUsableCJK(family: family)
        else {
            cjkFontNotice = ""
            return
        }
        cjkFontNotice = L10n.format("settings.status.cjkFontUnavailable", family)
    }

    /// A font installed or removed while this window is open: the list, the
    /// row and the preview all follow without a relaunch.
    private func fontsDidChange() async {
        MonospacedFontCatalog.refresh()
        refreshFontStatus()
        refreshCJKFontNotice()
        refreshPreviewFont()
        await loadFonts()
    }

    /// Tells a family AppKit does not know from one that exists but fails
    /// the grid's check — both fall back to System Monospaced, and neither
    /// should do it silently.
    private func refreshFontStatus() {
        resolvedFontFamily = configuration.fontFamily
        fontDetail = ""
        switch TerminalFont.resolution(forFamily: configuration.fontFamily) {
        case .resolved:
            fontStatus = RowStatus()
            fontDetail = Self.detail(forFamily: configuration.fontFamily)
            return
        case .missing(let requested):
            fontStatus = RowStatus(
                kind: .failed, message: L10n.format("settings.status.fontMissing", requested),
                actionTitle: L10n.text("settings.status.retry"))
        case .invalidForGrid(let requested):
            fontStatus = RowStatus(
                kind: .failed, message: L10n.format("settings.status.fontInvalidForGrid", requested),
                actionTitle: L10n.text("settings.status.retry"))
        }
    }

    func retryFontResolution() {
        Task { await fontsDidChange() }
    }
}
