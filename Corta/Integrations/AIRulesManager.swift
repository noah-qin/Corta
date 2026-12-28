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

import CryptoKit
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
/// - Writes use a pinned target and `PrivateFile.replace` so symlinks (dotfiles repos) and file
///   permissions are preserved atomically.
/// - Deterministic marker parsing refuses to overwrite malformed blocks (for
///   example if the user manually deleted the closing marker).
/// - When Corta creates a brand-new file, it prepends `createdHeader` so
///   removing the rule deletes the file cleanly, leaving zero residue.
nonisolated struct AIRulesManager: Sendable {
    static let templateVersion = 7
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

        Use the bundled `corta sim` CLI for iOS Simulators (`.app`) and Android Emulators (`.apk`). New panes start with device discovery. If a command returns `PERMISSION_DENIED`, stop and tell the user which access it needs in **Shell → Terminal and Connection → Simulator Permissions**. The user can grant it to this pane for 15 minutes.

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
                    let header = agent == .antigravity ? Self.skillHeader + "\n\n" : ""
                    let content = "\(header)\(Self.createdHeader)\n\n\(Self.managedBlock)\n"
                    try file.commit(content, operation: operation)
                }
                return nil
            }
            if installing, agent == .antigravity, !contents.hasPrefix(Self.skillHeader + "\n") {
                return L10n.text("simulator.aiRules.malformedDetail")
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
        AIAgentKind.allCases.compactMap { agent in
            remove(for: agent) == nil ? nil : displayPath(for: agent)
        }
    }

    func hasAnyInstalledRule() -> Bool {
        AIAgentKind.allCases.contains { agent in
            let current = status(for: agent)
            return current == .installed || current == .outdated || current == .malformed
        }
    }

    // MARK: - Deterministic marker parsing

    // SHA-256 of each historical block (markers included, LF endings).
    // Several unrelated edits shipped under v4. A version alone does not
    // establish that the user has left the contents intact.
    private static let legacyBlocks: Set<String> = [
        "ab1365dd67a7c2e668cb7a3202d10966a544ffbe84fcbc5bbad1778fcd4919e8", // v6 b4f9ba8e
        "94c9336aded84e8f8ee5fd5e560303df3e7f56f161512e240ff7d67a6c7fe402", // v5 49740dd0
        "a7c4955844fa4ea3368ed17b36c3b08ccbb3f3851fd560fcd20d0a6e5b9bf276", // v1 ebd555e4
        "c520488667f89708dde021fb5478048f077684f0cd8f232341cdcdd7cbe28981", // v2 26765ce8
        "b79b177d22b947793f07bbd70a29b5824b28afb136aa46e0a56f39f37b5bdf2e", // v3 335fd033
        "99239c5aa5a017b394da1a590c410554ab12aa158601b0f9cb0daaa0d20ebe29", // v4 4cd3699a
        "e476e730dfff78e291325a3a8b0cb36a72e0be023099318cb4161ac3697ef74d", // v4 a3a140e7
        "c3b010d3ba9c07ca113a5e76b83dc23ebda24b4b1863c4a3bb6e87f2ec82f7e9", // v4 ca619151
        "ab296014210e0dfbbb2631a5347212395d8246db13277826d764d971f22ff829", // v4 c38c0824
    ]

    private static func hasMarker(_ text: some StringProtocol) -> Bool {
        text.contains("<!-- corta-sim-") || text.contains("corta-sim-start") || text.contains("corta-sim-end")
    }

    static func classify(_ text: String) -> AIRuleStatus {
        guard hasMarker(text) else { return .notInstalled(directoryExists: false) }
        guard let range = findManagedBlockRange(in: text) else { return .malformed }
        let block = text[range].replacingOccurrences(of: "\r\n", with: "\n")
        if block.utf8.elementsEqual(managedBlock.utf8) { return .installed }
        let digest = SHA256.hash(data: Data(block.utf8)).map { String(format: "%02x", $0) }.joined()
        return legacyBlocks.contains(digest) ? .outdated : .malformed
    }

    private static func block(matching text: some StringProtocol) -> String {
        text.contains("\r\n") ? managedBlock.replacingOccurrences(of: "\n", with: "\r\n") : managedBlock
    }

    private static func isCreatedHeader(_ text: some StringProtocol) -> Bool {
        text == createdHeader + "\n\n" || text == skillHeader + "\n\n" + createdHeader + "\n\n"
    }

    private static func upserting(into text: String) -> String {
        if let blockRange = findManagedBlockRange(in: text) {
            var updated = text
            updated.replaceSubrange(blockRange, with: block(matching: text[blockRange]))
            return updated
        }
        // Preserve the presence of a final newline. With an unterminated
        // last line the separator goes before the block instead of after it.
        // Never turn an existing header alone into a deletable envelope.
        if isCreatedHeader(text) { return text + managedBlock }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        if text.isEmpty || text.last?.isNewline == true {
            return text + block(matching: text) + newline
        }
        return text + newline + block(matching: text)
    }

    /// Only the exact envelope emitted on creation authorizes deletion.
    private static func removingBlock(from text: String) -> String? {
        guard let range = findManagedBlockRange(in: text) else { return text }
        var before = text[..<range.lowerBound]
        var after = text[range.upperBound...]
        if isCreatedHeader(before) {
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
        guard let start = text.range(of: startMarkerPrefix), let end = text.range(of: endMarker),
            start.upperBound < end.lowerBound,
            start.lowerBound == text.startIndex || text[..<start.lowerBound].last?.isNewline == true,
            end.upperBound == text.endIndex || text[end.upperBound...].first?.isNewline == true,
            !hasMarker(text[..<start.lowerBound]),
            !hasMarker(text[end.upperBound...])
        else { return nil }
        return start.lowerBound..<end.upperBound
    }
}
