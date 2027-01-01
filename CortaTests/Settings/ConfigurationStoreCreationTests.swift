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

/// Opening Settings creates the file when there is none, and otherwise
/// leaves it as it is.
extension ConfigurationStoreTests {
    @Test func localSelectionCopiesPersistAndReloadIndependently() throws {
        defer { removeDirectory() }
        try writeFile("paste-warning = always\n")
        let store = ConfigurationStore(fileURL: file)
        #expect(store.configuration.copyOnSelectLocalOnly)
        #expect(store.update { $0.copyOnSelectLocalOnly = false })
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains("copy-on-select-local-only = false"))
        #expect(saved.contains("paste-warning = always"))
        #expect(!Configuration.parse(saved).configuration.copyOnSelectLocalOnly)
        #expect(!store.configuration.allowClipboardWrite)
        try writeFile("copy-on-select-local-only = true\nallow-clipboard-write = true\n")
        store.reload()
        #expect(store.configuration.copyOnSelectLocalOnly)
        #expect(store.configuration.allowClipboardWrite)
        try writeFile(saved)
        store.reload()
        #expect(!store.configuration.copyOnSelectLocalOnly)
        #expect(store.configuration.pasteWarning == .always)
    }

    @Test("opening Settings leaves an existing file as written and keeps a relative preset through a change")
    func openingSettingsDoesNotRewriteTheFile() async throws {
        defer { removeDirectory() }
        let original = "# mine\npreset.work.shell = zsh\nfont-size = 14\n"
        try writeFile(original)
        let store = ConfigurationStore(fileURL: file)
        #expect(store.createIfMissing())
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
        #expect(store.update { $0.bell = .audible })
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("preset.work.shell = zsh"))
    }

    @Test("opening Settings creates a missing file")
    func openingSettingsCreatesAMissingFile() async throws {
        defer { removeDirectory() }
        let store = ConfigurationStore(fileURL: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.configuration.copyOnSelectLocalOnly)
        #expect(store.createIfMissing())
        #expect(FileManager.default.fileExists(atPath: file.path))
        let initial = try String(contentsOf: file, encoding: .utf8)
        #expect(Configuration.parse(initial).configuration.copyOnSelectLocalOnly)
    }

    struct ExternalEditCase: Sendable, CustomTestStringConvertible {
        let name: String
        let line: String
        let verifyLoaded: @Sendable (Configuration) -> Bool
        let revert: @Sendable (inout Configuration) -> Void
        let verifyReverted: @Sendable (Configuration) -> Bool
        var testDescription: String { name }
    }

    nonisolated private static let externalEditCases: [ExternalEditCase] = [
        .init(
            name: "bool restore-windows",
            line: "restore-windows = false",
            verifyLoaded: { !$0.restoreWindows },
            revert: { $0.restoreWindows = true },
            verifyReverted: { $0.restoreWindows }),
        .init(
            name: "choice paste-warning",
            line: "paste-warning = always",
            verifyLoaded: { $0.pasteWarning == .always },
            revert: { $0.pasteWarning = .dangerous },
            verifyReverted: { $0.pasteWarning == .dangerous }),
        .init(
            name: "color input-source-direct-color",
            line: "input-source-direct-color = #0f0",
            verifyLoaded: { $0.inputSourceDirectColor == "#00ff00" },
            revert: { $0.inputSourceDirectColor = "" },
            verifyReverted: { $0.inputSourceDirectColor.isEmpty }),
        .init(
            name: "set status-items",
            line: "status-items = cpu,memory",
            verifyLoaded: { $0.statusItems == [.cpu, .memory] },
            revert: { $0.statusItems = Set(SystemMetrics.Item.allCases) },
            verifyReverted: { $0.statusItems == Set(SystemMetrics.Item.allCases) }),
        .init(
            name: "keybinding bind.split-right",
            line: "bind.split-right = ctrl+alt+r",
            verifyLoaded: { $0.keybindings[.splitRight] == Shortcut("r", [.control, .option]) },
            revert: { $0.keybindings.reset(.splitRight) },
            verifyReverted: { $0.keybindings[.splitRight] == TerminalCommand.splitRight.defaultShortcut }),
    ]

    @Test("hand-edited config keys and unknown keys survive store updates and revert cleanly",
          arguments: externalEditCases)
    func externalEditsAndStoreUpdatesPreserveUnknownKeys(_ entry: ExternalEditCase) throws {
        defer { removeDirectory() }
        try writeFile("# hand-edited\n\(entry.line)\nfuture-feature = preserved\n")
        let store = ConfigurationStore(fileURL: file, retryDelay: 60)
        #expect(entry.verifyLoaded(store.configuration))
        #expect(store.unknownKeys.contains { $0.0 == "future-feature" && $0.1 == "preserved" })

        #expect(store.update { $0.rows = 44 })
        let midText = try String(contentsOf: file, encoding: .utf8)
        #expect(midText.contains("future-feature = preserved"))
        let midReloaded = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        #expect(midReloaded.rows == 44)
        #expect(entry.verifyLoaded(midReloaded))

        #expect(store.update { entry.revert(&$0) })
        let finalText = try String(contentsOf: file, encoding: .utf8)
        #expect(finalText.contains("future-feature = preserved"))
        let finalReloaded = ConfigurationStore(fileURL: file, retryDelay: 60).configuration
        #expect(finalReloaded.rows == 44)
        #expect(entry.verifyReverted(finalReloaded))
    }
}

extension ConfigurationTests {
    struct MalformedScalarCase: Sendable, CustomTestStringConvertible {
        let key: String
        let badValue: String
        var testDescription: String { "\(key)=\(badValue)" }
    }

    private static let malformedScalarCases: [MalformedScalarCase] = [
        .init(key: "restore-windows", badValue: "maybe"),
        .init(key: "restore-ssh-destinations", badValue: "sometimes"),
        .init(key: "confirm-close", badValue: "ask"),
        .init(key: "notify-from-programs", badValue: "nope"),
        .init(key: "agent-status", badValue: "unknown"),
        .init(key: "update-auto-check", badValue: "daily"),
        .init(key: "suggest-applications-folder", badValue: "later"),
        .init(key: "copy-on-select-local-only", badValue: "local"),
        .init(key: "allow-clipboard-write", badValue: "allow"),
        .init(key: "secure-keyboard-entry", badValue: "locked"),
        .init(key: "focus-follows-mouse", badValue: "hover"),
        .init(key: "appearance", badValue: "sepia"),
        .init(key: "emoji-rendering", badValue: "vector"),
        .init(key: "input-source-indicator", badValue: "sometimes"),
        .init(key: "input-source-indicator-position", badValue: "bottom"),
        .init(key: "input-source-direct-color", badValue: "yellow"),
        .init(key: "input-source-ime-color", badValue: "#12345"),
        .init(key: "left-option", badValue: "super"),
        .init(key: "right-option", badValue: "super"),
        .init(key: "paste-warning", badValue: "strict"),
        .init(key: "link-activation", badValue: "double-click"),
        .init(key: "status-items", badValue: "cpu,bogus"),
        .init(key: "status-network-interface", badValue: "en/0"),
        .init(key: "status-network-interface", badValue: String(repeating: "a", count: 32)),
        .init(key: "columns", badValue: "wide"),
        .init(key: "rows", badValue: "tall"),
        .init(key: "line-spacing", badValue: "loose"),
        .init(key: "command-history-limit", badValue: "many"),
        .init(key: "notification-threshold", badValue: "soon"),
        .init(key: "open-file-command", badValue: "relative {file}"),
        .init(key: "agent-processes", badValue: "/bin/agent"),
        .init(key: "theme", badValue: "sepia:mono"),
    ]

    @Test("malformed scalar lines fall back to defaults, keep neighbors, and survive serialization",
          arguments: malformedScalarCases)
    func malformedScalarLinesFallBackAndSurviveRoundTrip(_ entry: MalformedScalarCase) {
        let text = "\(entry.key) = \(entry.badValue)\nscrollback-lines = 1234\n"
        let (parsed, unknown) = Configuration.parse(text)
        var expected = Configuration()
        expected.scrollbackLines = 1234
        #expect(parsed == expected)
        #expect(unknown.count == 1)
        #expect(unknown.first?.0 == entry.key && unknown.first?.1 == entry.badValue)
        let rewritten = parsed.serialized(preserving: unknown)
        #expect(rewritten.contains("\(entry.key) = \(entry.badValue)"))
        #expect(rewritten.contains("scrollback-lines = 1234"))
    }

    struct NumericConfigCase: Sendable, CustomTestStringConvertible {
        let key: String
        let input: String
        let expectedSerialized: String
        var testDescription: String { "\(key): \(input) -> \(expectedSerialized)" }
    }

    private static let numericConfigCases: [NumericConfigCase] = [
        .init(key: "columns", input: "19", expectedSerialized: "20"),
        .init(key: "columns", input: "20", expectedSerialized: "20"),
        .init(key: "columns", input: "500", expectedSerialized: "500"),
        .init(key: "columns", input: "501", expectedSerialized: "500"),
        .init(key: "rows", input: "4", expectedSerialized: "5"),
        .init(key: "rows", input: "5", expectedSerialized: "5"),
        .init(key: "rows", input: "300", expectedSerialized: "300"),
        .init(key: "rows", input: "301", expectedSerialized: "300"),
        .init(key: "font-size", input: "9", expectedSerialized: "10"),
        .init(key: "font-size", input: "10", expectedSerialized: "10"),
        .init(key: "font-size", input: "13.6", expectedSerialized: "14"),
        .init(key: "font-size", input: "24", expectedSerialized: "24"),
        .init(key: "font-size", input: "25", expectedSerialized: "24"),
        .init(key: "line-spacing", input: "0.5", expectedSerialized: "1"),
        .init(key: "line-spacing", input: "1.0", expectedSerialized: "1"),
        .init(key: "line-spacing", input: "1.17", expectedSerialized: "1.18"),
        .init(key: "line-spacing", input: "1.4", expectedSerialized: "1.4"),
        .init(key: "line-spacing", input: "2.0", expectedSerialized: "1.4"),
        .init(key: "scrollback-lines", input: "-1", expectedSerialized: "0"),
        .init(key: "scrollback-lines", input: "0", expectedSerialized: "0"),
        .init(key: "scrollback-lines", input: "100000", expectedSerialized: "100000"),
        .init(key: "scrollback-lines", input: "100001", expectedSerialized: "100000"),
        .init(key: "command-history-limit", input: "-1", expectedSerialized: "0"),
        .init(key: "command-history-limit", input: "0", expectedSerialized: "0"),
        .init(key: "command-history-limit", input: "10000", expectedSerialized: "10000"),
        .init(key: "command-history-limit", input: "10001", expectedSerialized: "10000"),
        .init(key: "notification-threshold", input: "0", expectedSerialized: "1"),
        .init(key: "notification-threshold", input: "0.5", expectedSerialized: "1"),
        .init(key: "notification-threshold", input: "1.5", expectedSerialized: "1.5"),
        .init(key: "notification-threshold", input: "90000", expectedSerialized: "90000"),
    ]

    @Test("numeric config keys clamp and snap canonically without becoming unknown",
          arguments: numericConfigCases)
    func numericConfigValuesClampAndSnapCanonically(_ entry: NumericConfigCase) {
        let (parsed, unknown) = Configuration.parse("\(entry.key) = \(entry.input)\n")
        #expect(unknown.isEmpty)
        let serialized = parsed.serialized()
        #expect(serialized.contains("\(entry.key) = \(entry.expectedSerialized)\n"))
        let (reparsed, reunknown) = Configuration.parse(serialized)
        #expect(reunknown.isEmpty)
        #expect(reparsed == parsed)
    }
}
