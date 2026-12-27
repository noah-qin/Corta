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

/// AI coding agents whose global instruction files Corta can manage.
nonisolated enum AIAgentKind: String, CaseIterable, Identifiable, Sendable {
    case claudeCode
    case codex
    case geminiCLI

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .geminiCLI: "Gemini CLI"
        }
    }

    var relativeDirectory: String {
        switch self {
        case .claudeCode: ".claude"
        case .codex: ".codex"
        case .geminiCLI: ".gemini"
        }
    }

    var relativeFilePath: String {
        switch self {
        case .claudeCode: ".claude/CLAUDE.md"
        case .codex: ".codex/AGENTS.md"
        case .geminiCLI: ".gemini/GEMINI.md"
        }
    }

    func directoryURL(in homeDirectory: URL = AppPaths.userHomeDirectory) -> URL {
        homeDirectory.appendingPathComponent(relativeDirectory, isDirectory: true)
    }

    func fileURL(in homeDirectory: URL = AppPaths.userHomeDirectory) -> URL {
        homeDirectory.appendingPathComponent(relativeFilePath)
    }
}

/// Status of Corta's managed English simulator rules block inside an agent file.
nonisolated enum AIRuleStatus: Equatable, Sendable {
    case notInstalled(directoryExists: Bool)
    case installed
    case outdated
    case malformed
    case unreadable(String)
}

/// Manages Corta's versioned, English-only iOS Simulator rules block inside
/// global AI agent instruction files (`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md`,
/// `~/.gemini/GEMINI.md`).
///
/// Design invariants:
/// - Writes use a pinned target and `PrivateFile.replace` so symlinks (dotfiles repos) and file
///   permissions are preserved atomically.
/// - Deterministic marker parsing refuses to overwrite malformed blocks (for
///   example if the user manually deleted the closing marker).
/// - When Corta creates a brand-new file, it prepends `createdHeader` so
///   removing the rule deletes the file cleanly, leaving zero residue.
nonisolated struct AIRulesManager: Sendable {
    static let templateVersion = 4
    static let startMarkerPrefix = "<!-- corta-sim-start"
    static let startMarker = "<!-- corta-sim-start v\(templateVersion) -->"
    static let endMarker = "<!-- corta-sim-end -->"
    static let createdHeader =
        "<!-- Created by Corta for Mobile Simulator AI rules; removing it in Corta Settings deletes this file. -->"

    /// English-only prompt strictly gated on `$CORTA_SOCKET` and mobile app projects.
    static let promptBody = """
        ## Corta Built-in iOS & Android Simulator (Corta Terminals Only)

        > **Scope**: Apply these instructions **only** when the environment variable `CORTA_SOCKET` is set **and** you are working on an iOS or Android app project. If `CORTA_SOCKET` is unset (or you are in another terminal), ignore this section completely and use `xcrun simctl` or `adb` directly.

        Use the bundled `corta sim` CLI for iOS Simulators (`.app`) and Android Emulators (`.apk`). New panes start with device discovery. If a command returns `PERMISSION_DENIED`, stop and tell the user which access it needs in **Shell → Terminal and Connection → Simulator Permissions**. The user can grant it to this pane for 15 minutes.

        1. Use `corta sim list --json` and choose one matching UDID. Keep passing `--udid <id> --json` to each command. Never print the IPC token or dump the environment.
        2. Use `corta sim run --udid <id> --app <path> --json` with the built .app or .apk. For an installed app use `launch --bundle-id <id>`. Check `ok`, `error.code` and the returned UDID. Stop on ambiguity or a target change.
        3. Check `status` and `capabilities`. On Android use `wait --bundle-id <package>` to verify the foreground app. On either platform use `wait --text <label>` for a visible milestone. A sent input alone does not establish success.
        4. Use `tap` or `swipe` with explicit `--units normalized` or `--units px`. Other actions include `home`, `back` (Android), `rotate left|right`, `fold` and `unfold` (only when listed by `capabilities`, stop recordings first), `key enter` and `text <value>`. Text input can replace the simulator clipboard. Do not paste secrets. Verify the result in the target field.
        5. When needed use `find --text <label>` or `assert --text <label>`. Prefer `--id` for Android resource IDs and iOS accessibility identifiers. iOS can fall back to OCR for text. Check the source and verify the actual field after typing. Use `inspect` only when the visible contents are safe to collect.
        6. Use `corta sim screenshot --udid <id> --json` for a native PNG. For requested video use `record start --out <new.mp4>`, then `record stop` and verify `recordingState` is `saved`. Use `record retry` on export failure. Choose fresh paths and avoid capturing sensitive information.
        7. Use `close` to hide the sidebar. Only use `--shutdown` when explicitly requested. See `corta sim --help` for syntax.
        """

    static var managedBlock: String {
        "\(startMarker)\n\(promptBody)\n\(endMarker)"
    }

    let homeDirectory: URL

    let operation: AIRuleOperation

    init(homeDirectory: URL = AppPaths.userHomeDirectory, operation: AIRuleOperation = AIRuleOperation()) {
        self.homeDirectory = homeDirectory
        self.operation = operation
    }

    static var current: AIRulesManager { AIRulesManager() }

    static var defaultFileURLs: [URL] {
        AIAgentKind.allCases.map { $0.fileURL() }
    }

    func displayPath(for agent: AIAgentKind) -> String {
        let url = agent.fileURL(in: homeDirectory)
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        guard path.hasPrefix(realHome) else { return path }
        return "~" + path.dropFirst(realHome.count)
    }

    func status(for agent: AIAgentKind) -> AIRuleStatus {
        let url = agent.fileURL(in: homeDirectory)
        let dirExists = FileManager.default.fileExists(atPath: agent.directoryURL(in: homeDirectory).path)
        switch UserFile.readTextBounded(at: url) {
        case .missing:
            return .notInstalled(directoryExists: dirExists)
        case .unreadable:
            return .unreadable(displayPath(for: agent))
        case .text(let contents):
            return Self.classify(contents)
        }
    }

    /// Installs or updates the managed English rules block for `agent`.
    /// Returns `nil` on success, or an error message describing the failure.
    @discardableResult
    func installOrUpdate(for agent: AIAgentKind) -> String? {
        edit(agent, installing: true)
    }

    @discardableResult
    func remove(for agent: AIAgentKind) -> String? {
        edit(agent, installing: false)
    }

    private func edit(_ agent: AIAgentKind, installing: Bool) -> String? {
        do {
            let file = try AIRuleFile(agent.fileURL(in: homeDirectory))
            guard let contents = file.contents else {
                if installing {
                    try file.commit("\(Self.createdHeader)\n\n\(Self.managedBlock)\n", operation: operation)
                }
                return nil
            }
            switch Self.classify(contents) {
            case .malformed:
                return L10n.text("simulator.aiRules.malformedDetail")
            case .installed where installing, .notInstalled where !installing:
                return nil
            case .installed, .outdated, .notInstalled:
                let updated = installing ? Self.upserting(into: contents) : Self.removingBlock(from: contents)
                try file.commit(updated, operation: operation)
                return nil
            case .unreadable:
                return displayPath(for: agent)
            }
        } catch {
            return error.localizedDescription
        }
    }

    /// Removes Corta's managed block from every known agent file.
    /// Returns the display paths of any files that failed to update.
    @discardableResult
    func removeAll() -> [String] {
        var failures: [String] = []
        for agent in AIAgentKind.allCases {
            let currentStatus = status(for: agent)
            guard currentStatus == .installed || currentStatus == .outdated else { continue }
            if remove(for: agent) != nil {
                failures.append(displayPath(for: agent))
            }
        }
        return failures
    }

    func hasAnyInstalledRule() -> Bool {
        AIAgentKind.allCases.contains { agent in
            let current = status(for: agent)
            return current == .installed || current == .outdated || current == .malformed
        }
    }

    // MARK: - Deterministic marker parsing

    static func classify(_ text: String) -> AIRuleStatus {
        guard let blockRange = findManagedBlockRange(in: text) else {
            let startCount = countStartMarkers(in: text)
            let endCount = countOccurrences(of: endMarker, in: text)
            if startCount > 0 || endCount > 0 {
                return .malformed
            }
            return .notInstalled(directoryExists: false)
        }
        let existing = String(text[blockRange])
        return existing == managedBlock ? .installed : .outdated
    }

    static func upserting(into text: String) -> String {
        if let blockRange = findManagedBlockRange(in: text) {
            var updated = text
            updated.replaceSubrange(blockRange, with: managedBlock)
            return updated
        }
        // Preserve the presence of a final newline. With an unterminated
        // last line the separator goes before the block instead of after it.
        // Never turn an existing header alone into a deletable envelope.
        if text == createdHeader + "\n\n" { return text + managedBlock }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        if text.isEmpty || text.last?.isNewline == true {
            return text + managedBlock + newline
        }
        return text + newline + managedBlock
    }

    /// Only the exact envelope emitted on creation authorizes deletion.
    static func removingBlock(from text: String) -> String? {
        guard let range = findManagedBlockRange(in: text) else { return text }
        var before = text[..<range.lowerBound]
        var after = text[range.upperBound...]
        if before == createdHeader + "\n\n" {
            if after == "\n" { return nil }
            if after.isEmpty { return String(before) }
        }
        if after.first?.isNewline == true {
            after.removeFirst()
        } else if after.isEmpty, before.last?.isNewline == true {
            before.removeLast()
        }
        return String(before) + after
    }

    private static func findManagedBlockRange(in text: String) -> Range<String.Index>? {
        let startCount = countStartMarkers(in: text)
        let endCount = countOccurrences(of: endMarker, in: text)
        guard startCount == 1, endCount == 1,
            let startBegin = text.range(of: startMarkerPrefix),
            let startLineEnd = text.range(of: "-->", range: startBegin.lowerBound..<text.endIndex),
            let endRange = text.range(of: endMarker),
            startLineEnd.upperBound <= endRange.lowerBound
        else {
            return nil
        }
        // Reject partial markers that aren't standalone lines with a closing `-->`.
        let markerHeader = text[startBegin.lowerBound..<startLineEnd.upperBound]
        guard !markerHeader.contains("\n") else { return nil }
        return startBegin.lowerBound..<endRange.upperBound
    }

    private static func countStartMarkers(in text: String) -> Int {
        countOccurrences(of: startMarkerPrefix, in: text)
    }

    private static func countOccurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var searchStart = haystack.startIndex
        while let found = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            count += 1
            searchStart = found.upperBound
        }
        return count
    }
}
