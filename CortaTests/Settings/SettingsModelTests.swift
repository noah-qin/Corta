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

import CoreText
import Foundation
import Synchronization
import Testing

@testable import Corta

/// `SettingsModel`'s clamping and validation, tested directly rather than
/// through a live window and its toolbar delegate. `SettingsModel` writes
/// through `ConfigurationStore.shared`, so these tests restore whatever
/// they change.
@MainActor
@Suite(.configurationSerialized)
struct SettingsModelTests {
    private actor FontScan {
        private var result: CheckedContinuation<[MonospacedFontCatalog.Entry], Never>?
        private var started: CheckedContinuation<Void, Never>?

        func load() async -> [MonospacedFontCatalog.Entry] {
            await withCheckedContinuation { continuation in
                result = continuation
                started?.resume()
                started = nil
            }
        }
        func waitUntilStarted() async {
            if result != nil { return }
            await withCheckedContinuation { started = $0 }
        }
        func finish(_ entries: [MonospacedFontCatalog.Entry]) {
            result?.resume(returning: entries)
            result = nil
        }
    }

    /// Counts the time this loop saw, a tick at a time, as the target's
    /// shared `waitUntil` does: in a full run another test can hold the main
    /// actor for seconds, and the completion this waits for is queued behind
    /// the loop's own wake-up. A deadline on the clock spent that stall and
    /// gave up one turn before the answer ran.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let ceiling = .seconds(5) * testTimeoutScale
        let clock = SuspendingClock()
        var waited = Duration.zero
        var last = clock.now
        while !condition() {
            if waited > ceiling { return false }
            try? await Task.sleep(for: .milliseconds(20))
            let now = clock.now
            waited += min(last.duration(to: now), .milliseconds(50))
            last = now
        }
        return true
    }

    @Test("a shell-integration write that failed offers Retry, which repeats it")
    func shellIntegrationFailureOffersRetry() async {
        let model = SettingsModel()
        // The page checks the real files as it opens; let that finish first.
        #expect(await waitUntil { !model.isCheckingShellIntegration })
        final class Attempts: Sendable { let count = Mutex(0) }
        let attempts = Attempts()
        model.checkShellIntegration { _ in
            attempts.count.withLock { $0 += 1 }
            return ["~/.zshrc"]
        }
        #expect(await waitUntil { !model.isCheckingShellIntegration })
        #expect(model.shellIntegrationStatus.kind == .failed)
        #expect(model.shellIntegrationStatus.actionTitle == L10n.text("settings.status.retry"))
        model.toggleShellIntegration()
        #expect(await waitUntil { !model.isCheckingShellIntegration })
        #expect(attempts.count.withLock { $0 } == 2)
    }

    @Test("a shell-integration action that does not finish in time frees the row and offers Retry")
    func shellIntegrationTimeoutFreesTheRow() async {
        let model = SettingsModel()
        #expect(await waitUntil { !model.isCheckingShellIntegration })
        model.checkShellIntegration(timeout: .milliseconds(50)) { _ in
            Thread.sleep(forTimeInterval: 1)
            return []
        }
        #expect(await waitUntil { !model.isCheckingShellIntegration })
        #expect(model.shellIntegrationStatus.message == L10n.text("settings.status.shellIntegrationTimedOut"))
        #expect(model.shellIntegrationStatus.actionTitle == L10n.text("settings.status.retry"))
        #expect(model.shellIntegrationRetry != nil)
    }

    @Test("an older font scan cannot replace a newer list")
    func olderFontScanCannotOverwriteNewerResults() async {
        let model = SettingsModel()
        let scan = FontScan()
        let older = Task { await model.loadFonts(monospaced: { await scan.load() }, cjk: { [] }) }
        await scan.waitUntilStarted()
        let newest = MonospacedFontCatalog.Entry(name: "newest", origin: .apple, hasCJK: false)
        await model.loadFonts(monospaced: { [newest] }, cjk: { [] })
        await scan.finish([.init(name: "old", origin: .apple, hasCJK: false)])
        await older.value
        #expect(model.availableFonts == [newest])
    }

    @Test("a cancelled settings task never publishes its font scan")
    func cancelledFontScanDoesNotPublish() async {
        let model = SettingsModel()
        let scan = FontScan()
        let task = Task { await model.loadFonts(monospaced: { await scan.load() }, cjk: { [] }) }
        await scan.waitUntilStarted()
        task.cancel()
        await scan.finish([.init(name: "cancelled", origin: .apple, hasCJK: false)])
        await task.value
        #expect(model.availableFonts.isEmpty)
        #expect(model.availableCJKFonts.isEmpty)
    }

    @Test func explicitAppearanceImmediatelyUpdatesPreview() {
        let model = SettingsModel()
        let original = model.appearance
        defer { model.set(\.appearance, original) }
        model.set(\.appearance, .dark)
        #expect(model.previewIsDark)
        model.set(\.appearance, .light)
        #expect(!model.previewIsDark)
    }

    @Test func invalidWeightNoticeTracksEditsThatKeepTheSameFace() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        try "font-weight = impossible".write(to: file, atomically: true, encoding: .utf8)
        let store = ConfigurationStore(fileURL: file)
        let model = SettingsModel(store: store)
        #expect(model.hasInvalidFontWeight && model.fontWeight == .regular)
        try "font-weight = regular # ok\nfuture = kept".write(to: file, atomically: true, encoding: .utf8)
        store.reload()
        #expect(await waitUntil { !model.hasInvalidFontWeight })
    }

    /// The picker writes only what the grid can lay out (D12), and the
    /// preview follows the family it wrote.
    @Test func aFontFamilyIsWrittenOnlyWhenVerified() {
        let model = SettingsModel()
        let original = model.fontFamily
        defer { model.setFontFamily(original) }

        model.setFontFamily("Menlo")
        #expect(model.fontFamily == "Menlo")
        #expect(model.fontStatus.kind == .none)
        #expect(CTFontCopyFamilyName(model.previewFont) as String == "Menlo")

        model.setFontFamily("Helvetica")
        #expect(model.fontFamily == "Menlo")
        #expect(model.saveStatus.kind == .adjusted)

        model.setFontFamily(Configuration.systemFontFamily)
        #expect(model.fontFamily == Configuration.systemFontFamily)
    }

    @Test("a scrollback value outside 0...100,000 is clamped and reported")
    func scrollbackIsClamped() {
        let model = SettingsModel()
        let original = model.scrollbackLines
        defer { model.setScrollbackLines(original) }

        model.setScrollbackLines(-5)
        #expect(model.scrollbackLines == 0)
        #expect(model.saveStatus.kind == .adjusted)

        model.setScrollbackLines(2_000_000)
        #expect(model.scrollbackLines == 100_000)
        #expect(model.saveStatus.kind == .adjusted)
    }

    @Test("a font size outside 10...24 is clamped")
    func fontSizeIsClamped() {
        let model = SettingsModel()
        let original = model.fontSize
        defer { model.setFontSize(original) }

        model.setFontSize(2)
        #expect(model.fontSize == 10)

        model.setFontSize(200)
        #expect(model.fontSize == 24)
    }

    @Test("columns and rows are clamped to their grid bounds")
    func columnsAndRowsAreClamped() {
        let model = SettingsModel()
        let originalColumns = model.columns
        let originalRows = model.rows
        defer {
            model.setColumns(originalColumns)
            model.setRows(originalRows)
        }

        model.setColumns(1)
        #expect(model.columns == 20)
        model.setColumns(10_000)
        #expect(model.columns == 500)

        model.setRows(0)
        #expect(model.rows == 5)
        model.setRows(10_000)
        #expect(model.rows == 300)
    }

    @Test("the notification threshold is clamped to 1...86,400 seconds")
    func notificationThresholdIsClamped() {
        let model = SettingsModel()
        let original = model.notificationThreshold
        defer { model.setNotificationThreshold(original) }

        model.setNotificationThreshold(0)
        #expect(model.notificationThreshold == 1)

        model.setNotificationThreshold(1_000_000)
        #expect(model.notificationThreshold == 86_400)
    }

    @Test("a value inside every bound is written unchanged and reported as saved, not adjusted")
    func valueInBoundsIsNotClamped() async {
        let model = SettingsModel()
        let original = model.fontSize
        defer { model.setFontSize(original) }

        model.setFontSize(16)
        #expect(model.fontSize == 16)
        await model.waitForPendingEdits()
        #expect(model.saveStatus.kind == .saved)
    }

    // MARK: - The open-file command

    @Test("an open-file command whose first word isn't an absolute path is refused")
    func openFileCommandRejectsRelativePath() {
        let model = SettingsModel()
        let original = model.openFileCommand
        defer { model.setOpenFileCommand(original) }

        model.setOpenFileCommand("code {file}:{line}")
        #expect(model.openFileCommand == original, "the unusable template must not be written")
        #expect(model.saveStatus.kind == .adjusted)
    }

    @Test("an open-file command naming an unknown placeholder is refused")
    func openFileCommandRejectsUnknownPlaceholder() {
        let model = SettingsModel()
        let original = model.openFileCommand
        defer { model.setOpenFileCommand(original) }

        model.setOpenFileCommand("/usr/bin/open {oops}")
        #expect(model.openFileCommand == original)
        #expect(model.saveStatus.kind == .adjusted)
    }

    @Test("a usable open-file command is written")
    func openFileCommandAcceptsUsableTemplate() async {
        let model = SettingsModel()
        let original = model.openFileCommand
        defer { model.setOpenFileCommand(original) }

        model.setOpenFileCommand("/usr/bin/open {file}:{line}")
        #expect(model.openFileCommand == "/usr/bin/open {file}:{line}")
        await model.waitForPendingEdits()
        #expect(model.saveStatus.kind == .saved)
    }

    @Test("the preview font is rebuilt when the size changes, and only then")
    func previewFontFollowsTheSize() {
        let model = SettingsModel()
        let original = model.fontSize
        defer { model.setFontSize(original) }

        model.setFontSize(16)
        #expect(CTFontGetSize(model.previewFont) == 16)
        let before = model.previewFont
        model.set(\.copyOnSelect, model.copyOnSelect)
        #expect(model.previewFont === before, "an unrelated change must not rebuild the face")
    }

    // MARK: - Conditional visibility

    @Test("listedThemes mirrors what the config file actually defines")
    func listedThemesMirrorsTheStore() {
        let model = SettingsModel()
        // `SettingsView` hides the theme row when this is under two — this
        // pins that `listedThemes` is a live read of the store rather than
        // a value that could go stale, which is what the row's visibility
        // actually depends on.
        #expect(model.listedThemes.map(\.name) == Theme.all(in: ConfigurationStore.shared.configuration).map(\.name))
    }

    @Test("the notification-permission notice never shows while the setting itself is off")
    func notificationNoticeHiddenWhenSettingOff() {
        let model = SettingsModel()
        let original = model.notifyOnLongTask
        defer { model.set(\.notifyOnLongTask, original) }

        model.set(\.notifyOnLongTask, false)
        #expect(model.notificationPermissionNotice.kind == .none)
    }

    @Test("the directory-history clear action is offered only when there is history to clear")
    func directoryHistoryActionFollowsCount() {
        let model = SettingsModel()
        let hasHistory = DirectoryHistoryStore.shared.history.entries.count > 0
        #expect((model.directoryHistoryStatus.actionTitle != nil) == hasHistory)
    }
}

extension SettingsModelTests {
    @Test func commandHistoryBounds() {
        let model = SettingsModel()
        let original = model.commandHistoryLimit
        defer { model.setCommandHistoryLimit(original) }
        model.setCommandHistoryLimit(-1)
        #expect(model.commandHistoryLimit == 0)
        model.setCommandHistoryLimit(20_000)
        #expect(model.commandHistoryLimit == 10_000)
    }
    @Test func presetEditorRejectsDuplicatesAndRoundTrips() {
        let model = SettingsModel()
        var preset = Preset(name: "ui-test-unique-preset")
        preset.shell = "/bin/sh"
        preset.arguments = ["-l"]
        preset.environment = ["EDITOR": "vim"]
        defer { model.removePreset(preset.name) }
        #expect(model.savePreset(preset, replacing: nil) == .saved)
        #expect(model.savePreset(preset, replacing: nil) == .invalid)
        preset.directory = "/tmp"
        #expect(model.savePreset(preset, replacing: preset.name) == .saved)
        #expect(model.presets.first { $0.name == preset.name } == preset)
        #expect(!SettingsModel.validPresetName("a.b"))
        #expect(!SettingsModel.validPresetName("a b"))
    }
}

@MainActor
@Suite(.configurationSerialized)
struct HistoryClearTests {
    @Test func clearingOneStoreLeavesTheOtherIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DirectoryHistoryStore(fileURL: root.appendingPathComponent("directories"))
        let hosts = RecentHostsStore(fileURL: root.appendingPathComponent("hosts"))
        let host = try SSHTarget.parse(host: "test-box", user: "", port: "").get()
        paths.record("/test")
        hosts.record(host)
        paths.flush()
        hosts.flush()
        let dialog = HistoryClearConfirmation()
        var deletions = 0
        for accepted in [false, true] {
            await dialog.request(
                title: "Directories", count: { String($0) }, snapshot: { paths.history.entries },
                clear: { deletions += 1; await paths.clear() }, refresh: {},
                confirm: { _, count in accepted && count == "1" })
            #expect(paths.history.entries.isEmpty == accepted)
            #expect(hosts.targets == [host])
        }
        paths.record("/later")
        paths.flush()
        for accepted in [false, true] {
            await dialog.request(
                title: "Hosts", count: { String($0) }, snapshot: { hosts.targets },
                clear: { deletions += 1; await hosts.clear() }, refresh: {},
                confirm: { _, count in accepted && count == "1" })
            #expect(hosts.targets.isEmpty == accepted)
            #expect(paths.history.entries["/later"] != nil)
        }
        #expect(deletions == 2)
    }

    @Test func onlyConfirmedUnchangedDataIsClearedOnce() async {
        let dialog = HistoryClearConfirmation()
        var items: [String]? = []
        var writes = 0
        var prompts = 0
        var refreshes = 0

        @MainActor func request(_ accepted: Bool, replace: Bool = false) async {
            await dialog.request(
                title: "History", count: { String($0) }, snapshot: { items },
                clear: { writes += 1 }, refresh: { refreshes += 1 },
                confirm: { title, count in
                    #expect(title == "History" && count == "1")
                    prompts += 1
                    await request(true)
                    if replace { items = ["new"] }
                    return accepted
                })
        }
        await request(true)
        items = nil
        await request(true)
        #expect(prompts == 0)
        items = ["old"]
        await request(false)
        await request(true, replace: true)
        #expect(writes == 0)
        await request(true)
        #expect(writes == 1 && prompts == 3 && refreshes == 5)
    }
}

extension SettingsModelTests {
    @Test func invalidNumberLeavesFileUntouchedAndShowsBounds() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let model = SettingsModel(store: ConfigurationStore(fileURL: file))
        let columns = SettingsNumberField(
            model, label: "settings.label.columns", width: 54, range: Configuration.columnsRange,
            value: \.columns, set: model.setColumns)

        for text in ["", "invalid", "33xyz", 40.5.formatted()] {
            columns.submit(text, original: 120)
            await model.waitForPendingEdits()
            #expect(model.columns == 120)
            #expect(model.saveStatus.kind == .adjusted)
            #expect(model.saveStatus.message.contains("\(20.formatted())–\(500.formatted())"))
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        columns.submit("501", original: 120)
        await model.waitForPendingEdits()
        #expect(model.columns == 500)
        #expect(model.saveStatus.kind == .adjusted)

        let threshold = SettingsNumberField(threshold: model)
        threshold.submit(1.5.formatted(), original: 30)
        await model.waitForPendingEdits()
        #expect(model.notificationThreshold == 1.5)
        model.saveStatus = RowStatus(kind: .failed, message: "Retry")
        threshold.submit("invalid", original: 1.5)
        #expect(model.saveStatus.kind == .failed)
    }

    @Test func disappearingNumericDraftRespectsSameFieldResetAndMergesOtherEdits() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let store = ConfigurationStore(fileURL: file)
        let model = SettingsModel(store: store)
        model.setColumns(187)
        await model.waitForPendingEdits()
        let field = SettingsNumberField(
            model, label: "settings.label.columns", width: 54, range: Configuration.columnsRange,
            value: \.columns, set: model.setColumns)

        let other = ConfigurationStore(fileURL: file)
        #expect(other.update { $0.columns = 120 })
        store.reload()
        model.refresh()
        let revision = store.textRevision
        field.submit("225", original: 187)
        await model.waitForPendingEdits()
        #expect(model.columns == 120)
        #expect(store.textRevision == revision)
        #expect(model.saveStatus.kind == .adjusted)

        #expect(other.update { $0.rows = 50 })
        store.reload()
        model.refresh()
        field.submit("226", original: 120)
        await model.waitForPendingEdits()
        let reopened = ConfigurationStore(fileURL: file).configuration
        #expect(reopened.columns == 226)
        #expect(reopened.rows == 50)
    }
}
