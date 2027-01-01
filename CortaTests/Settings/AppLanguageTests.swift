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
import Testing

@testable import Corta

@MainActor
struct AppLanguageTests {
    @Test func defaultAndUnknownLanguagesFollowMacOS() {
        #expect(Configuration.parse("font-size = 15").configuration.appLanguage == .system)
        let invalid = Configuration.parse("app-language = not-a-locale")
        #expect(invalid.configuration.appLanguage == .system)
        #expect(invalid.unknown.contains { $0.0 == "app-language" && $0.1 == "not-a-locale" })
        let key = "settings.label.appLanguage"
        #expect(L10n.Catalog(language: .system).text(key) == Bundle.main.localizedString(
            forKey: key, value: nil, table: nil))
    }

    @Test func choicesMatchTheInstalledCatalogs() {
        let choices = AppLanguage.allCases.filter { $0 != .system }
        #expect(Set(choices.map(\.rawValue)) == Set(Bundle.main.localizations).subtracting(["Base"]))
        #expect(Set(choices.map(\.displayName)).count == choices.count)
    }

    @Test(arguments: AppLanguage.allCases.filter { $0 != .system })
    func explicitLanguageUsesItsOwnSettingsAndMenuStrings(_ language: AppLanguage) throws {
        let path = try #require(Bundle.main.path(forResource: language.rawValue, ofType: "lproj"))
        let expected = try #require(Bundle(path: path))
        let catalog = L10n.Catalog(language: language)
        let sidebar = SettingsView.Category.allCases.map(\.titleKey)
        for key in sidebar + ["settings.label.appLanguage", "settings.help.appLanguage",
                             "settings.search.placeholder", "common.cancel", "command.focusDown"] {
            let value = catalog.text(key)
            #expect(value != key)
            #expect(value == expected.localizedString(forKey: key, value: nil, table: nil))
        }
        var config = Configuration()
        config.appLanguage = language
        #expect(Configuration.parse(config.serialized()).configuration.appLanguage == language)
    }

    @Test func germanRangeFeedbackSupportsPluralLabels() {
        let german = L10n.Catalog(language: .german)
        let message = german.format(
            "settings.status.clamped", arguments: [german.text("settings.label.columns"), "20", "500", "500"])
        #expect(message == "Für „Spalten“ gilt der Bereich 20 bis 500. Gespeichert wurde 500.")
    }

    @Test func explicitLanguageSelectsPluralRulesAndPositionedCounts() {
        let french = L10n.Catalog(language: .french)
        let english = L10n.Catalog(language: .english)
        #expect(french.format("ui.sftp.itemCount", arguments: [0]) == "0 élément")
        #expect(english.format("ui.sftp.itemCount", arguments: [0]) == "0 items")
        #expect(french.format("sftp.transfer.files", arguments: [0, 4]) == "0 fichier sur 4")
        #expect(english.format("sftp.transfer.files", arguments: [0, 4]) == "0 of 4 files")
        #expect(french.format("sftp.transfer.files", arguments: [2, 7]) == "2 fichiers sur 7")
        #expect(english.format("sftp.transfer.files", arguments: [0, 1]) == "0 of 1 file")
    }

    @Test func savedChoiceSurvivesReopeningAndCanBeReset() async throws {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config")
        let original = "rows = 42\nbind.close = \nbind.split-right = ctrl+s\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let model = SettingsModel(store: ConfigurationStore(fileURL: file))
        let running = L10n.language
        for language in [AppLanguage.simplifiedChinese, .brazilianPortuguese, .system] {
            model.set(\.appLanguage, language)
            await model.waitForPendingEdits()
            let reopened = ConfigurationStore(fileURL: file)
            #expect(reopened.configuration.appLanguage == language)
            #expect(reopened.configuration.rows == 42)
            #expect(reopened.configuration.keybindings[.close] == nil)
            #expect(reopened.configuration.keybindings[.splitRight] == Shortcut.parse("ctrl+s"))
            #expect(model.configuration.appLanguage == language)
            #expect(L10n.language == running)
        }
    }

    @Test func languageSearchFindsTheGeneralPicker() {
        #expect(Setting.appLanguage.details.category == .general)
        for query in ["app-language", "App Language", "界面语言", "日本語", "Português"] {
            #expect(SettingsSearch.results(query, updates: false).first == .control(.appLanguage))
        }
    }

    nonisolated private static let explicitLanguages: [AppLanguage] =
        AppLanguage.allCases.filter { $0 != .system }

    @Test("every explicit language resolves all settings, commands, formatted notices, and missing-key fallback",
          arguments: Self.explicitLanguages)
    func allSettingsCommandsAndFallbacksResolveAcrossLanguages(_ language: AppLanguage) {
        let catalog = L10n.Catalog(language: language)
        let leakedSpecifiers = ["%@", "%d", "%lld", "%1$@"]

        for setting in Setting.allCases {
            let key = setting.details.title
            let resolved = catalog.text(key)
            #expect(!resolved.isEmpty && resolved != key, "\(language.rawValue) missing setting \(key)")
            for token in leakedSpecifiers {
                #expect(!resolved.contains(token), "\(language.rawValue) leaked \(token) in \(key)")
            }
        }

        for command in TerminalCommand.allCases {
            let resolved = command.localizedTitle { catalog.text($0) }
            #expect(!resolved.isEmpty, "\(language.rawValue) empty title for \(command.rawValue)")
            for token in leakedSpecifiers {
                #expect(!resolved.contains(token), "\(language.rawValue) leaked \(token) in \(command.rawValue)")
            }
        }

        let formatted = [
            catalog.format("duration.minutesSeconds", arguments: [2, 15]),
            catalog.format("notification.failed", arguments: [7]),
            catalog.format("settings.status.fontMissing", arguments: ["TestFont"]),
            catalog.format("ui.sftp.itemCount", arguments: [3]),
        ]
        for text in formatted {
            #expect(!text.isEmpty)
            for token in leakedSpecifiers {
                #expect(!text.contains(token), "\(language.rawValue) leaked \(token) in \(text)")
            }
        }

        // Missing keys deterministically fall back to the key string without crashing.
        let nonexistent = "nonexistent.qa.fallback.key"
        #expect(catalog.text(nonexistent) == nonexistent)
    }

    @Test("persisting every app-language choice never mutates running UI language, Locale, or shell env")
    func savingAllLanguagesPreservesRunningSessionLocaleAndEnvironment() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config")
        let model = SettingsModel(store: ConfigurationStore(fileURL: file, retryDelay: 60))

        let runningLanguage = L10n.language
        let initialLocale = Locale.current.identifier
        let initialLang = ProcessInfo.processInfo.environment["LANG"]
        let initialLCAll = ProcessInfo.processInfo.environment["LC_ALL"]

        for language in AppLanguage.allCases {
            model.set(\.appLanguage, language)
            await model.waitForPendingEdits()
            let reopened = ConfigurationStore(fileURL: file, retryDelay: 60)
            #expect(reopened.configuration.appLanguage == language)
            #expect(L10n.language == runningLanguage)
            #expect(Locale.current.identifier == initialLocale)
            #expect(ProcessInfo.processInfo.environment["LANG"] == initialLang)
            #expect(ProcessInfo.processInfo.environment["LC_ALL"] == initialLCAll)
        }
    }
}
