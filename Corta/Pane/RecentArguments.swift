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

import CortaTerminal
import Foundation

/// Recognises a deliberately narrow set of literals on demand. Nothing
/// observes input or appends to a history while commands are running.
nonisolated enum RecentArguments {
    enum Kind: Sendable { case path, sha, branch, container, port, request }

    struct Argument: Equatable, Sendable {
        let kind: Kind
        let value: String
    }

    struct Entry: Sendable {
        let argument: Argument
        let content: SelectionContent
    }

    struct ScanResult: Sendable {
        let entries: [Entry]
        let hasOlderOutput: Bool
        let skippedLines: Bool
        let reachedLimit: Bool
    }

    static let limit = 80

    static func entries(in grid: Grid) -> [Entry] {
        scan(in: grid).entries
    }

    static func scan(in grid: Grid) -> ScanResult {
        guard !grid.isAlternateScreenActive else {
            return ScanResult(entries: [], hasOlderOutput: false, skippedLines: false, reachedLimit: false)
        }
        var result: [Entry] = []
        var seen = Set<String>()
        let output = PaneOutputLines(grid: grid, rows: (-grid.scrollback.count)...grid.cursor.row)
        let lines = output.lines
        let excluded = privateKeyRows(in: lines)
        for index in lines.indices.reversed() {
            guard !excluded.contains(index), let line = lines[index] else { continue }
            let fresh = arguments(in: line.text).reversed().filter { seen.insert($0.value).inserted }
            guard !fresh.isEmpty else { continue }
            let content = PaneOutputLines.content(of: line, in: grid)
            for argument in fresh {
                result.append(Entry(argument: argument, content: content))
                if result.count == limit {
                    return ScanResult(
                        entries: result, hasOlderOutput: output.hasOlderLines || index > lines.startIndex,
                        skippedLines: output.skippedLines, reachedLimit: true)
                }
            }
        }
        return ScanResult(
            entries: result, hasOlderOutput: output.hasOlderLines,
            skippedLines: output.skippedLines, reachedLimit: false)
    }

    /// Base64 in a key can look like a path. A bounded scan may see only
    /// one delimiter, so exclude through the corresponding scan edge.
    private static func privateKeyRows(in lines: [LogicalLine?]) -> IndexSet {
        var excluded = IndexSet()
        var start: Int?
        for (index, line) in lines.enumerated() {
            guard let text = line?.text, text.contains("PRIVATE KEY-----") else { continue }
            if text.contains("-----BEGIN "), start == nil { start = index }
            if text.contains("-----END ") {
                excluded.insert(integersIn: (start ?? 0)..<(index + 1))
                start = nil
            }
        }
        if let start { excluded.insert(integersIn: start..<lines.count) }
        return excluded
    }

    private static let tokens = try? NSRegularExpression(
        pattern: #"(?:^|\s)(?:"([^"]+)"|'([^']+)'|([^\s"']+))(?=\s|$)"#)
    private static let sensitive = try? NSRegularExpression(
        pattern: #"(?i)passw(?:or)?d|passphrase|bearer|authorization|cookie|secret|token"#
            + #"|(?:api|access|private)[_-]?key"#
            + #"|(?<![a-z0-9+.-])[a-z][a-z0-9+.-]*+://[^\s/@]+@"#
            + #"|(?<!\S)(?:-u|--user)(?:[ \t]+|=)(?=[^\s:]*:)"#
            + #"|-----BEGIN |\b(?:gh[pousr]_|github_pat_|sk-|xox[baprs]-|AKIA|glpat-)"#
            + #"|\b(?:npm_|ASIA)[a-z0-9_-]{12,}|\beyJ[a-z0-9_-]{5,}\.[a-z0-9_-]{4,}\.[a-z0-9_-]{8,}"#)
    private static let trim = CharacterSet(charactersIn: "{}(),;")
    private static let unsafe = CharacterSet(charactersIn: "$\u{60};&|<>\\\n\r")
    private static let branches = ["feature/", "feat/", "fix/", "bugfix/", "release/", "hotfix/", "refs/heads/"]

    static func arguments(in line: String) -> [Argument] {
        guard line.utf8.count <= 4_096, ProgramText.clean(line, limit: 4_096) == line,
              let tokens, let sensitive else { return [] }
        // In these commands -p is a password, even when it looks like a port or commit ID.
        if line.contains("-p"), ["docker login", "podman login", "sshpass", "mysql"].contains(where: {
            line.contains($0)
        }), line.range(of: #"(?<!\S)-p"#, options: .regularExpression) != nil {
            return []
        }
        let text = line as NSString
        let range = NSRange(location: 0, length: text.length)
        guard sensitive.firstMatch(in: line, range: range) == nil else { return [] }
        var previous = ""
        var result: [Argument] = []
        for match in tokens.matches(in: line, range: range).prefix(128) {
            guard let index = (1...3).first(where: { match.range(at: $0).location != NSNotFound })
            else { continue }
            let token = text.substring(with: match.range(at: index)).trimmingCharacters(in: trim)
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let label = parts.count == 2 ? String(parts[0]) : previous
            if let argument = classify(String(parts.last ?? ""), label: label) {
                result.append(argument)
            }
            if !token.hasPrefix("-") || ["--name", "--port", "-p", "--container", "--branch"].contains(token) {
                previous = token.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            }
        }
        return result
    }

    private static func classify(_ value: String, label: String) -> Argument? {
        guard !value.isEmpty, value.utf8.count <= 512, !value.hasPrefix("-"),
              value.rangeOfCharacter(from: unsafe) == nil else { return nil }
        let key = label.lowercased().filter(\.isLetter)
        if let port = port(value, key: key) { return Argument(kind: .port, value: port) }
        if let kind = identifier(value, key: key) { return Argument(kind: kind, value: value) }
        if branches.contains(where: value.hasPrefix) { return Argument(kind: .branch, value: value) }
        guard !value.contains("://"), !value.contains("@"), value != "/" else { return nil }
        let path = String(value.prefix { $0 != ":" })
        if path.contains("/") || hasFileExtension(path) { return Argument(kind: .path, value: path) }
        return nil
    }

    private static func identifier(_ value: String, key: String) -> Kind? {
        guard value.allSatisfy({ $0.isLetter || $0.isNumber || "._/-".contains($0) }) else { return nil }
        if ["checkout", "switch", "branch", "ref"].contains(key) { return .branch }
        if ["container", "containerid", "pod", "logs", "exec", "inspect", "restart", "name"].contains(key) {
            return .container
        }
        if ["xrequestid", "requestid", "reqid", "traceid", "xtraceid"].contains(key)
            || UUID(uuidString: value) != nil || value.hasPrefix("req-") || value.hasPrefix("req_") {
            return .request
        }
        if (7...40).contains(value.utf8.count), value.allSatisfy(\.isHexDigit), value.contains(where: \.isLetter) {
            return .sha
        }
        return nil
    }

    private static func port(_ value: String, key: String) -> String? {
        var candidate = value
        if let colon = value.lastIndex(of: ":") {
            let host = value[..<colon]
            guard ["localhost", "0.0.0.0", "127.0.0.1", "::1", "[::1]", "*", ""].contains(String(host))
                    || host.hasPrefix("http://") || host.hasPrefix("https://") else { return nil }
            candidate = String(value[value.index(after: colon)...].prefix { $0 != "/" })
        } else if key != "port", key != "p" {
            return nil
        }
        guard candidate.utf8.count <= 5, candidate.allSatisfy(\.isNumber),
              let port = UInt16(candidate), port > 0 else { return nil }
        return candidate
    }

    private static func hasFileExtension(_ path: String) -> Bool {
        guard let dot = path.lastIndex(of: "."), dot != path.startIndex else { return false }
        let suffix = path[path.index(after: dot)...].lowercased()
        return ["swift", "js", "ts", "tsx", "py", "rs", "go", "java", "kt", "c", "cpp", "h", "md", "txt",
                "sh", "log", "yaml", "yml", "json", "toml", "xml", "css", "html", "sql"].contains(suffix)
    }
}
