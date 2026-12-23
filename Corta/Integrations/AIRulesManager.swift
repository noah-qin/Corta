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
/// - Writes go through `UserFile.write` so symlinks (dotfiles repos) and file
///   permissions are preserved atomically.
/// - Deterministic marker parsing refuses to overwrite malformed blocks (for
///   example if the user manually deleted the closing marker).
/// - When Corta creates a brand-new file, it prepends `createdHeader` so
///   removing the rule deletes the file cleanly, leaving zero residue.
nonisolated struct AIRulesManager: Sendable {
    static let templateVersion = 2
    static let startMarkerPrefix = "<!-- corta-sim-start"
    static let startMarker = "<!-- corta-sim-start v\(templateVersion) -->"
    static let endMarker = "<!-- corta-sim-end -->"
    static let createdHeader =
        "<!-- Created by Corta for Mobile Simulator AI rules; removing it in Corta Settings deletes this file. -->"

    /// English-only prompt strictly gated on `$CORTA_SOCKET` and mobile app projects.
    static let promptBody = """
        ## Corta Built-in iOS & Android Simulator (Corta Terminals Only)

        > **Scope**: Apply these instructions **only** when the environment variable `CORTA_SOCKET` is set **and** you are working on an iOS or Android app project. If `CORTA_SOCKET` is unset (or you are in another terminal), ignore this section completely and use `xcrun simctl` or `adb` directly.

        This terminal is running inside **Corta** with its opt-in Simulator sidebar enabled. Control both iOS Simulators (`.app`) and Android Emulators (`.apk`) using the bundled `corta sim` CLI (no Xcode or Android Studio GUI needed):

        - List available devices: `corta sim list` (or `--platform ios`, `--platform android`, `--booted`)
        - Open sidebar, boot device, install and launch app:
          - iOS: `corta sim run --platform ios --device "iPhone 17" --app <path/to/MyApp.app>`
          - Android: `corta sim run --platform android --device "Medium Phone" --app <path/to/MyApp.apk>`
        - Capture a screenshot (returns PNG path in Corta's private temp folder): `corta sim screenshot`
        - Save screenshot to a specific path: `corta sim screenshot --out <path.png>`
        - Tap screen (0...1 normalized or pixel coordinates): `corta sim tap --x 0.5 --y 0.5`
        - Swipe screen: `corta sim swipe --from-x 0.5 --from-y 0.8 --to-x 0.5 --to-y 0.2 --duration 0.3`
        - Close sidebar (add `--shutdown` to also shut down the device): `corta sim close`
        - Show help: `corta sim --help`

        ### Verification Workflow
        1. After changing mobile UI code and building the `.app` or `.apk`, run `corta sim run` to preview the app in Corta's sidebar.
        2. Run `corta sim screenshot`, inspect the returned PNG image for layout defects or runtime errors, and fix any issues before reporting completion.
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
            let content = "\(Self.createdHeader)\n\n\(Self.managedBlock)\n"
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
        if trimmed.isEmpty || trimmed == createdHeader {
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
