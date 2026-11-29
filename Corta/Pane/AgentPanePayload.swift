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

nonisolated struct AgentPanePayload {
    let text: String
    let sourceName: String

    // Each field is optional provenance from the source snapshot.
    // swiftlint:disable:next function_parameter_count
    static func make(
        text: String, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        var body = Body()
        body.append(text)
        return make(body: body.rendered(), paneName: paneName, host: host, directory: directory,
                    command: command, exitStatus: exitStatus)
    }

    // swiftlint:disable:next function_parameter_count
    static func make(
        range: SelectionRange, in grid: Grid, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        var body = Body()
        Selection.forEachTextFragment(of: range, in: grid) {
            guard !Task.isCancelled else { return false }
            body.append($0)
            return true
        }
        guard !Task.isCancelled else { return nil }
        return make(body: body.rendered(), paneName: paneName, host: host, directory: directory,
                    command: command, exitStatus: exitStatus)
    }

    // swiftlint:disable:next function_parameter_count
    private static func make(
        body: String?, paneName: String, host: String?, directory: String?,
        command: String?, exitStatus: Int?
    ) -> Self? {
        guard let body else { return nil }
        func field(_ value: String?, limit: Int = 1024) -> String? {
            guard let value else { return nil }
            // Bound the input before normalizing line breaks in a grid-sourced field.
            let singleLine = String(value.unicodeScalars.prefix(limit).map {
                CharacterSet.newlines.contains($0) || $0.value == 9 ? " " : String($0)
            }.joined())
            let cleaned = ProgramText.clean(singleLine, limit: limit)
                .trimmingCharacters(in: .whitespaces)
            return cleaned.isEmpty ? nil : cleaned
        }

        let sourceName = field(paneName) ?? "Terminal"
        let parts = [
            "from " + sourceName, field(host).map { "host " + $0 }, field(directory),
            field(command, limit: 200).map { "$ " + $0 }, exitStatus.map { "exit \($0)" },
        ].compactMap { $0 }
        var consecutive = 0
        var longest = 2
        for byte in body.utf8 {
            consecutive = byte == 96 ? consecutive + 1 : 0
            longest = max(longest, consecutive)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let separator = body.hasSuffix("\n") ? "" : "\n"
        return Self(
            text: "[\(parts.joined(separator: " · "))]\n\(fence)\n\(body)\(separator)\(fence)",
            sourceName: sourceName)
    }

    private struct Body {
        private static let headLimit = 8 * 1024
        private static let tailLimit = 24 * 1024
        private static let bodyLimit = headLimit + tailLimit

        private var prefix: [UInt8] = []
        private var suffix: [UInt8] = []
        private var byteCount = 0
        private var newlines = 0

        mutating func append(_ fragment: String) {
            for scalar in fragment.unicodeScalars {
                let value = scalar.value
                if value < 127 {
                    guard value >= 32 || value == 9 || value == 10 else { continue }
                    appendByte(UInt8(value))
                } else if value >= 160, !ConcealingScalars.contains(value) {
                    for byte in scalar.utf8 { appendByte(byte) }
                }
            }
        }

        private mutating func appendByte(_ byte: UInt8) {
            byteCount += 1
            if byte == 10 { newlines += 1 }
            if byteCount <= Self.bodyLimit {
                prefix.append(byte)
                return
            }
            if suffix.isEmpty {
                suffix = Array(prefix.suffix(Self.tailLimit + 1))
                prefix.removeLast(prefix.count - Self.headLimit)
            }
            // Compact in chunks; retain the byte before the tail window so a
            // line beginning at exactly the window's start survives.
            if suffix.count == 2 * Self.tailLimit {
                suffix.removeFirst(suffix.count - Self.tailLimit - 1)
            }
            suffix.append(byte)
        }

        func rendered() -> String? {
            guard byteCount > 0 else { return nil }
            guard byteCount > Self.bodyLimit else { return String(decoding: prefix, as: UTF8.self) }
            let headEnd = prefix.lastIndex(of: 10).map { $0 + 1 } ?? 0
            let tailStart = suffix.count - Self.tailLimit
            let tailEndOfOmission = suffix[tailStart - 1] == 10
                ? tailStart : suffix[tailStart...].firstIndex(of: 10).map { $0 + 1 } ?? suffix.count
            let head = prefix[..<headEnd]
            let tail = suffix[tailEndOfOmission...]
            let partial = tail.isEmpty && suffix.last != 10 ? 1 : 0
            let omittedLines = newlines - head.count(where: { $0 == 10 }) - tail.count(where: { $0 == 10 }) + partial
            let omittedBytes = byteCount - head.count - tail.count
            let label = omittedLines == 1 ? "line" : "lines"
            return String(decoding: head, as: UTF8.self)
                + "[… \(omittedLines) \(label) (\(omittedBytes) bytes) omitted …]\n"
                + String(decoding: tail, as: UTF8.self)
        }
    }
}
