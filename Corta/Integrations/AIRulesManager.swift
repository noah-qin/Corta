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
    case antigravity

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .geminiCLI: "Gemini CLI"
        case .antigravity: "Antigravity (agy)"
        }
    }

    var relativeDirectory: String {
        switch self {
        case .claudeCode: ".claude"
        case .codex: ".codex"
        case .geminiCLI: ".gemini"
        case .antigravity: ".agents/skills/corta-simulator"
        }
    }

    var relativeFilePath: String {
        switch self {
        case .claudeCode: ".claude/CLAUDE.md"
        case .codex: ".codex/AGENTS.md"
        case .geminiCLI: ".gemini/GEMINI.md"
        case .antigravity: ".agents/skills/corta-simulator/SKILL.md"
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
/// - Writes go through `UserFile.write` so symlinks (dotfiles repos) and file
///   permissions are preserved atomically.
/// - Deterministic marker parsing refuses to overwrite malformed blocks (for
///   example if the user manually deleted the closing marker).
/// - When Corta creates a brand-new file, it prepends `createdHeader` so
///   removing the rule deletes the file cleanly, leaving zero residue.
nonisolated struct AIRulesManager: Sendable {
    static let templateVersion = 6
    static let skillHeader = """
        ---
        name: corta-simulator
        description: Read the current Corta sidebar selection before operating an iOS or Android simulator from Corta.
        ---
        """
    static let startMarkerPrefix = "<!-- corta-sim-start"
    static let startMarker = "<!-- corta-sim-start v\(templateVersion) -->"
    static let endMarker = "<!-- corta-sim-end -->"
    static let createdHeader =
        "<!-- Created by Corta for Mobile Simulator AI rules; removing it in Corta Settings deletes this file. -->"

    /// English-only prompt strictly gated on `$CORTA_SOCKET` and mobile app projects.
    static let promptBody = """
        ## Corta Built-in iOS & Android Simulator (Corta Terminals Only)

        When TERM_PROGRAM=Corta, CORTA_SOCKET is set and CORTA_SIMULATOR_CLI=1, first run
        `corta sim status --json` for every sidebar or mobile simulator request.
        Elsewhere ignore these instructions. Never print the IPC token, socket or environment.

        1. Read data.selectedDevice. Never guess the current sidebar from simctl or adb.
           If unbound, use `corta sim list --json` and let the user choose when ambiguous.
           Pass `--udid <id> --expect-udid <id> --selection-epoch <epoch> --json` on commands for the selected device.
           On DEVICE_CHANGED, read status again before taking any action. Do not reuse the old target.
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

    init(homeDirectory: URL = AppPaths.userHomeDirectory) {
        self.homeDirectory = homeDirectory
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
        let url = agent.fileURL(in: homeDirectory)
        switch UserFile.readTextBounded(at: url) {
        case .missing:
            let header = agent == .antigravity ? Self.skillHeader + "\n\n" : ""
            let content = "\(header)\(Self.createdHeader)\n\n\(Self.managedBlock)\n"
            do {
                try UserFile.write(content, to: url)
                return nil
            } catch {
                return error.localizedDescription
            }
        case .unreadable(let error):
            return error.localizedDescription
        case .text(let contents):
            switch Self.classify(contents) {
            case .installed:
                return nil
            case .malformed:
                return L10n.text("simulator.aiRules.malformedDetail")
            case .outdated, .notInstalled:
                guard agent != .antigravity || contents.hasPrefix(Self.skillHeader) else {
                    return L10n.text("simulator.aiRules.malformedDetail")
                }
                let updated = Self.upserting(into: contents)
                do {
                    try UserFile.write(updated, to: url)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            case .unreadable:
                return displayPath(for: agent)
            }
        }
    }

    /// Removes Corta's managed rules block from `agent`'s instruction file.
    /// Deletes the file if it was created by Corta and holds nothing else.
    /// Returns `nil` on success, or an error message on failure.
    @discardableResult
    func remove(for agent: AIAgentKind) -> String? {
        let url = agent.fileURL(in: homeDirectory)
        switch UserFile.readTextBounded(at: url) {
        case .missing:
            return nil
        case .unreadable(let error):
            return error.localizedDescription
        case .text(let contents):
            switch Self.classify(contents) {
            case .notInstalled:
                return nil
            case .malformed:
                return L10n.text("simulator.aiRules.malformedDetail")
            case .installed, .outdated:
                guard let remaining = Self.removingBlock(from: contents) else {
                    do {
                        let target = UserFile.resolvingLinks(url)
                        try FileManager.default.removeItem(at: target)
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
                do {
                    try UserFile.write(remaining, to: url)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            case .unreadable:
                return displayPath(for: agent)
            }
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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "\(managedBlock)\n"
        }
        let base = text.hasSuffix("\n") ? text : text + "\n"
        let separator = base.hasSuffix("\n\n") ? "" : "\n"
        return "\(base)\(separator)\(managedBlock)\n"
    }

    /// Returns the cleaned text with the managed block removed, or `nil` when
    /// the file was created by Corta and contains nothing else.
    static func removingBlock(from text: String) -> String? {
        guard let blockRange = findManagedBlockRange(in: text) else { return text }
        var before = String(text[..<blockRange.lowerBound])
        var after = String(text[blockRange.upperBound...])

        while before.hasSuffix("\n") { before.removeLast() }
        while after.hasPrefix("\n") { after.removeFirst() }

        let joined: String
        if before.isEmpty {
            joined = after
        } else if after.isEmpty {
            joined = before
        } else {
            joined = before + "\n\n" + after
        }

        let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == createdHeader || trimmed == skillHeader + "\n\n" + createdHeader {
            return nil
        }
        return joined + "\n"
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
