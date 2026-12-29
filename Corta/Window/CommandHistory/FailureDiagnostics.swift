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

/// Run only after the user inspects a failed command. No grid, pane or
/// unredacted context is kept by the recent failures panel.
nonisolated struct FailureDiagnostics {
    struct Entry: Sendable {
        let reference: FileReferenceDetection.Reference?
        let message: String
        let context: String
        let content: SelectionContent
        var count = 1

        func agentPayload(paneName: String, status: Int) -> AgentPanePayload? {
            AgentPanePayload.make(text: context, paneName: paneName, host: nil, directory: nil,
                                  command: nil, exitStatus: status)
        }

        var summary: String { count == 1 ? message : "×\(count)  \(message)" }
    }

    private struct Identity: Hashable {
        let path: String?
        let line: Int?
        let column: Int?
        let message: String
    }

    let entries: [Entry]
    private(set) var isPartial = false
    static let limit = 100

    init(grid: Grid, record: CommandRecord) {
        guard record.didFail, let output = PaneOutputLines.markedOutput(of: record, in: grid)
        else { entries = []; return }
        let scan = PaneOutputLines(grid: grid, rows: output.start.row...output.end.row)
        isPartial = scan.hasOlderLines || scan.skippedLines
        let lines = scan.lines
        var results: [Entry] = []
        var indices: [Identity: Int] = [:]
        for index in lines.indices.reversed() {
            guard let line = lines[index], !line.text.isEmpty else { continue }
            let reference = Self.reference(in: line)
            guard reference != nil || Self.isError(line.text) else { continue }
            let message = ShareRedaction.mask(line.text.trimmingCharacters(in: .whitespaces))
            let key = Identity(path: reference?.path, line: reference?.line,
                               column: reference?.column, message: message)
            if let previous = indices[key] {
                results[previous].count += 1
                continue
            }
            // Keep counting repeats in the bounded scan, even when no more groups fit.
            guard results.count < Self.limit else {
                isPartial = true
                continue
            }
            let neighbors = lines[max(index - 1, 0)...min(index + 1, lines.count - 1)].compactMap { $0 }
            let range = SelectionRange(
                start: .init(row: neighbors.first?.firstRow ?? line.firstRow, column: 0),
                end: .init(row: neighbors.last?.lastRow ?? line.lastRow, column: grid.columns - 1))
            let context = ShareRedaction.mask(neighbors.map(\.text).joined(separator: "\n"))
            indices[key] = results.count
            results.append(Entry(reference: reference, message: message, context: context,
                                 content: Selection.content(of: range, in: grid)))
        }
        entries = results.reversed()
    }

    private static func isError(_ text: String) -> Bool {
        text.range(of: #"(?i)(?:^|\s)(?:error(?:\[[^]]+\])?|fatal|panic|fail(?:ed)?|[\w.]*exception)\b"#,
                   options: .regularExpression) != nil
    }

    /// Colon references already handle Swift, Clang, Rust and stack traces.
    /// Also accept TypeScript/MSBuild coordinates and Python tracebacks.
    static func reference(in line: LogicalLine) -> FileReferenceDetection.Reference? {
        if let reference = FileReferenceDetection.references(in: line).first(where: {
            ($0.path.contains(".") || $0.path.contains("/")) && ($0.column ?? 1) > 0
        }) { return reference }
        let text = line.text as NSString
        for pattern in patterns {
            guard let match = pattern.firstMatch(in: line.text, range: NSRange(location: 0, length: text.length)),
                  let number = Int(text.substring(with: match.range(at: 2))), number > 0 else { continue }
            var column: Int?
            if match.numberOfRanges > 3, match.range(at: 3).location != NSNotFound {
                guard let value = Int(text.substring(with: match.range(at: 3))), value > 0 else { continue }
                column = value
            }
            let path = text.substring(with: match.range(at: 1))
            guard path.contains(".") || path.contains("/") else { continue }
            let start = text.substring(to: match.range.location).count
            let end = start + text.substring(with: match.range).count - 1
            guard let first = line.position(at: start), let last = line.position(at: end) else { continue }
            return .init(path: path, line: number, column: column, range: SelectionRange(
                start: .init(row: first.row, column: first.column), end: .init(row: last.row, column: last.column)))
        }
        return nil
    }

    private static let patterns: [NSRegularExpression] = [
        #"^\s*File "([^":]+)", line (\d{1,9})(?!\d)"#,
        #"^\s*([~./\w][\w.+\-/ ]*)\((\d{1,9})(?:,\s*(\d{1,9}))?\)\s*:"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }
}
