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
import Testing

@testable import Corta

@MainActor struct SystemStatusAndThemeEditorTests {
    @Test func statusConfigurationRoundTripsAndUnknownItemsArePreserved() {
        let (config, unknown) = Configuration.parse(
            "status-bar = true\nstatus-items = cpu,thermal\nstatus-network-interface = en0")
        #expect(config.statusBar)
        #expect(config.statusItems == [.cpu, .thermal])
        #expect(config.statusNetworkInterface == "en0")
        #expect(unknown.isEmpty)
        #expect(Configuration.parse(config.serialized()).configuration == config)
        #expect(!Configuration().statusBar)
        let (_, future) = Configuration.parse("status-items = cpu,unknown-metric")
        #expect(future.count == 1)
    }

    @Test func deltasHandleCPUWrapAndNetworkResetsWithoutSpikes() {
        #expect(SystemMetricsSampler.cpuUsage(previous: [10, 0, 90, 0], current: [30, 0, 170, 0]) == 20)
        #expect(SystemMetricsSampler.cpuUsage(previous: [1, 1, 1, 1], current: [1, 1, 1, 1]) == nil)
        #expect(SystemMetricsSampler.cpuUsage(previous: [UInt32.max - 9, 0, 0, 0], current: [10, 0, 20, 0]) == 50)
        #expect(SystemMetricsSampler.counterDelta(1000, 10) == 0)
        #expect(SystemMetricsSampler.counterDelta(UInt32.max - 9, 10) == 20)
    }

    @Test func networkUsesOnlyOneInterfaceAndExplicitMissingInterfacesStayUnavailable() {
        let names = ["en0", "utun2", "awdl0"]
        #expect(SystemMetricsSampler.selectInterface(names, requested: "auto", primary: "en0") == "en0")
        #expect(SystemMetricsSampler.selectInterface(names, requested: "utun2", primary: "en0") == "utun2")
        #expect(SystemMetricsSampler.selectInterface(names, requested: "missing", primary: "en0") == nil)
        #expect(SystemMetricsSampler.selectInterface(names, requested: "auto", primary: nil) == "en0")
        #expect(SystemMetricsSampler.selectInterface([], requested: "auto", primary: nil) == nil)
    }

    @Test func autoInterfaceCreatesItsDynamicStoreOnce() async {
        let sampler = SystemMetricsSampler()
        _ = await sampler.sample(items: [.network], interface: "auto")
        _ = await sampler.sample(items: [.network], interface: "auto")
        #expect(await sampler.dynamicStoreCreations == 1)
        _ = await sampler.sample(items: [.network], interface: "en0")
        #expect(await sampler.dynamicStoreCreations == 1, "a named interface does not look up the primary")
    }

    @Test func nativeMetricsReadRealLocalState() async throws {
        let sampler = SystemMetricsSampler()
        let value = await sampler.sample(items: Set(SystemMetrics.Item.allCases), interface: "auto")
        #expect(value.cpuPercent == nil)
        #expect(value.load.count == 3)
        #expect(try #require(value.memoryUsed) > 0)
        #expect(value.memoryUsed! <= value.memoryTotal)
        #expect(value.memoryCompressed != nil)
        #expect(try #require(value.diskAvailable) >= 0)
        #expect(value.thermal != nil)
        try await Task.sleep(for: .milliseconds(250))
        let second = await sampler.sample(items: Set(SystemMetrics.Item.allCases), interface: "auto")
        #expect(try #require(second.cpuPercent) >= 0)
        #expect(second.cpuPercent! <= 100)
        await sampler.reset()
        let reset = await sampler.sample(items: [.cpu, .network], interface: "missing")
        #expect(reset.cpuPercent == nil)
        #expect(reset.downloadRate == nil)
    }

    private func makeStore() throws -> (ConfigurationStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "corta-features-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (ConfigurationStore(fileURL: directory.appendingPathComponent("config")), directory)
    }

    @Test func samplerIsSharedAndStopsAfterTheLastVisibleClient() throws {
        let (config, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        config.update { $0.statusBar = true; $0.statusItems = [.cpu] }
        let metrics = SystemMetricsStore(store: config)
        let first = UUID(), second = UUID()
        metrics.setActive(true, client: first)
        metrics.setActive(true, client: second)
        #expect(metrics.isSampling)
        metrics.setActive(false, client: first)
        #expect(metrics.isSampling)
        metrics.setActive(false, client: second)
        #expect(!metrics.isSampling)
        config.update { $0.statusBar = false }
        metrics.setActive(true, client: first)
        #expect(!metrics.isSampling)
        metrics.setActive(false, client: first)
    }

    @Test func themeDraftDoesNotTouchTheConfigUntilSaveAndRoundTripsBothVariants() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = store.configuration
        let editor = ThemeEditorModel(source: .corta, editing: false)
        editor.displayName = "Midnight"
        editor.setColor(1, Theme.color("#101018")!)
        editor.isDark = false
        editor.setColor(2, Theme.color("#ff00ff")!)
        #expect(store.configuration == before)
        #expect(editor.save(to: store))
        let theme = try #require(Theme.named(editor.themeID, in: store.configuration))
        #expect(theme.dark.background == Theme.color("#101018"))
        #expect(theme.light.cursor == Theme.color("#ff00ff"))
        #expect(store.configuration.theme == editor.themeID)
        let reparsed = Configuration.parse(try String(contentsOf: store.fileURL, encoding: .utf8)).configuration
        #expect(reparsed == store.configuration)
        #expect(Theme.corta.dark != theme.dark)
    }

    @Test func themeColorsClampExtendedSRGBAndRejectNonFiniteComponents() {
        let editor = ThemeEditorModel(source: .corta, editing: false)
        editor.setColor(1, SIMD4(-0.2, 1.2, 0.5, 0.2))
        #expect(editor.color(1) == SIMD4(0, 1, 0.5, 1))
        #expect(Theme.hex(editor.color(1)) == "#00ff80")
        editor.setColor(1, SIMD4(.nan, 0, 0, 1))
        #expect(editor.color(1) == SIMD4(0, 1, 0.5, 1))
    }

    @Test func invalidThemeFieldsStayLocalToTheDraft() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = ThemeEditorModel(source: .corta, editing: false)
        let revision = store.textRevision
        editor.displayName = "   "
        #expect(editor.nameError == L10n.text("settings.themeNameRequired"))
        editor.displayName = String(repeating: "x", count: 81)
        #expect(editor.nameError == L10n.text("settings.themeNameLong"))
        editor.displayName = "a\nb"
        #expect(editor.nameError == L10n.text("theme.invalidName"))
        editor.displayName = String(repeating: "x", count: 80)
        #expect(editor.canSave)
        editor.setHex("zz0", at: 0)
        editor.setHex("#1234", at: 4)
        #expect(editor.invalidFields == [0, 4])
        #expect(!editor.save(to: store))
        #expect(store.textRevision == revision)
        editor.setHex("abc", at: 0)
        #expect(editor.invalidFields == [4])
        editor.isDark = false
        #expect(editor.canSave)
        editor.setHex("", at: 1)
        editor.restoreVariant()
        #expect(editor.canSave)
        editor.isDark = true
        #expect(editor.color(0) == Theme.color("#aabbcc"))
        #expect(store.textRevision == revision)
    }

    @Test func failedSheetSavesKeepTheDraftInTheEditorAndRespectOtherPendingWrites() throws {
        let (store, directory) = try makeStore()
        defer {
            chmod(directory.path, 0o700)
            try? FileManager.default.removeItem(at: directory)
        }
        let editor = ThemeEditorModel(source: .corta, editing: false)
        let model = SettingsModel(store: store)
        var preset = Preset(name: "local")
        preset.shell = "/bin/sh"
        try #require(chmod(directory.path, 0o500) == 0)
        #expect(!editor.save(to: store))
        #expect(!store.hasPendingEdits)
        #expect(model.savePreset(preset, replacing: nil) != .saved)
        #expect(!store.hasPendingEdits)
        try #require(chmod(directory.path, 0o700) == 0)
        editor.displayName = "Corrected"
        #expect(editor.save(to: store))
        preset.shell = "/bin/zsh"
        #expect(model.savePreset(preset, replacing: nil) == .saved)
        let reopened = ConfigurationStore(fileURL: store.fileURL)
        #expect(reopened.configuration.customThemes.map(\.displayName) == ["Corrected"])
        #expect(reopened.configuration.presets == [preset])

        try #require(chmod(directory.path, 0o500) == 0)
        #expect(!store.update { $0.columns = 180 })
        let pending = try #require(store.pendingMutations.first?.id)
        #expect(!editor.save(to: store))
        #expect(store.pendingMutations.map(\.id) == [pending])
    }

    @Test func staleEditorWriteAdoptsTheExternalRevisionWithoutQueuingItsDraft() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = store.fileURL
        let external = "columns = 173\nfuture-key = new\n"
        let saved = store.update(retainFailedEdit: false) { configuration in
            configuration.columns = 148
            try? external.write(to: file, atomically: true, encoding: .utf8)
        }
        #expect(!saved)
        #expect(!store.hasPendingEdits)
        #expect(store.configuration.columns == 173)
        #expect(store.syncedText == external)
        #expect(store.unknownKeys.first?.1 == "new")
        #expect(try String(contentsOf: file, encoding: .utf8) == external)
    }

    @Test func themeSaveRejectsInvalidNamesAndConcurrentEdits() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = ThemeEditorModel(source: .corta, editing: false)
        editor.displayName = "bad#name"
        #expect(!editor.save(to: store))
        editor.displayName = "First"
        #expect(editor.save(to: store))
        let existing = try #require(store.configuration.customThemes.first)
        let editing = ThemeEditorModel(source: existing, editing: true)
        store.update { $0.customThemes.removeAll() }
        #expect(!editing.save(to: store))
        #expect(store.configuration.customThemes.isEmpty)
    }
}

extension SystemStatusAndThemeEditorTests {
    @Test("restoreVariant resets only the active appearance and leaves the opposite variant untouched",
          arguments: [true, false])
    func restoreVariantResetsOnlyActiveSide(_ activeIsDark: Bool) {
        let editor = ThemeEditorModel(source: .corta, editing: false)
        let darkFG = Theme.color("#112233")!
        let darkBG = Theme.color("#223344")!
        let darkCursor = Theme.color("#334455")!
        let darkAnsi = Theme.color("#445566")!
        let lightFG = Theme.color("#abcdef")!
        let lightBG = Theme.color("#fedcba")!
        let lightCursor = Theme.color("#010203")!
        let lightAnsi = Theme.color("#a0b0c0")!

        editor.isDark = true
        editor.setColor(0, darkFG)
        editor.setColor(1, darkBG)
        editor.setColor(2, darkCursor)
        editor.setColor(3, darkAnsi)

        editor.isDark = false
        editor.setColor(0, lightFG)
        editor.setColor(1, lightBG)
        editor.setColor(2, lightCursor)
        editor.setColor(3, lightAnsi)

        editor.isDark = activeIsDark
        editor.restoreVariant()

        if activeIsDark {
            #expect(editor.dark == Theme.corta.dark)
            #expect(editor.light.foreground == lightFG)
            #expect(editor.light.background == lightBG)
            #expect(editor.light.cursor == lightCursor)
            #expect(editor.light.ansi[0] == lightAnsi)
        } else {
            #expect(editor.light == Theme.corta.light)
            #expect(editor.dark.foreground == darkFG)
            #expect(editor.dark.background == darkBG)
            #expect(editor.dark.cursor == darkCursor)
            #expect(editor.dark.ansi[0] == darkAnsi)
        }
    }

    nonisolated enum ThemeTargetSide: String, CaseIterable, Sendable {
        case darkOnly
        case lightOnly
        case both

        var selectsForDark: Bool? {
            switch self {
            case .darkOnly: true
            case .lightOnly: false
            case .both: nil
            }
        }
    }

    @Test("ThemeEditorModel selects only the targeted appearance side on save",
          arguments: ThemeTargetSide.allCases)
    func themeEditorSelectsOnlyTargetedAppearance(_ target: ThemeTargetSide) throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(store.update { config in
            config.theme = "corta"
            config.darkTheme = "solarized"
        })

        let editor = ThemeEditorModel(source: .corta, editing: false)
        editor.displayName = "Scoped \(target.rawValue)"
        editor.selectsForDark = target.selectsForDark
        #expect(editor.save(to: store))

        let savedID = editor.themeID
        switch target {
        case .darkOnly:
            #expect(store.configuration.theme == "corta")
            #expect(store.configuration.darkTheme == savedID)
        case .lightOnly:
            #expect(store.configuration.theme == savedID)
            #expect(store.configuration.darkTheme == "solarized")
        case .both:
            #expect(store.configuration.theme == savedID)
            #expect(store.configuration.darkTheme == nil)
        }
    }

    @Test("SystemMetricsStore stops sampling when statusItems becomes empty and resumes when re-enabled")
    func samplerStopsWhenStatusItemsBecomeEmptyAndResumesOnReEnable() throws {
        let (config, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(config.update { $0.statusBar = true; $0.statusItems = [.cpu] })
        let metrics = SystemMetricsStore(store: config)
        let client = UUID()
        metrics.setActive(true, client: client)
        #expect(metrics.isSampling)

        #expect(config.update { $0.statusItems = [] })
        metrics.setActive(true, client: client)
        #expect(!metrics.isSampling)

        #expect(config.update { $0.statusItems = [.memory] })
        metrics.setActive(true, client: client)
        #expect(metrics.isSampling)
        metrics.setActive(false, client: client)
        #expect(!metrics.isSampling)
    }
}
