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

/// Best-effort filtering of a bounded, already formatted transfer. The source
/// grid, undo history and normal manual copies are never rewritten.
nonisolated enum ShareRedaction {
    private static let privateKey = #"(?:[A-Z0-9]+ )*PRIVATE KEY-----"#
    private static let credential = #"(?:password|passwd|passphrase|(?:access|refresh|session|_?auth|id)?token|"#
        + #"(?:client)?secret|api[_-]?key|access[_-]?key|cookie)"#
    private static let value = #""(?:[^"\\\r\n]|\\.)*"?|'(?:[^'\\\r\n]|\\.)*'?|[^\s,;&\]}]+"#
    private static let assignment = #"((?:\b|\w[_-])"# + credential + #"["']?[ \t]*[:=][ \t]*|--"#
        + credential + #"[ \t]+)(?:"# + value + ")"
    private static let rules: [(String, String)] = [
        ("-----BEGIN " + privateKey + #"[\s\S]*?(?:-----END "# + privateKey + #"|\z)"#, "<redacted>"),
        (#"(\b(?:bearer|basic)[ \t]+)[^\s,;"']+"#, "$1<redacted>"),
        (#"(\b(?:authorization|cookie)["']?[ \t]*[:=][ \t]*)[^\r\n]+"#, "$1<redacted>"),
        (#"((?<!\S)(?:-u|--user)(?:[ \t]+|=))(?=[^\s:]*:)(?:"# + value + ")", "$1<redacted>"),
        (assignment, "$1<redacted>"),
        // Bound failed attempts on a long line of dotted identifiers.
        (#"(\b[a-z][a-z0-9+.-]{0,31}://)[^\s/?#]+@"#, "$1<redacted>@"),
        (#"\b(?:gh[pousr]_|github_pat_|glpat-|npm_|sk-|xox[baprs]-|AKIA|ASIA)[a-z0-9_-]{12,}"#, "<redacted>"),
        (#"\beyJ[a-z0-9_-]{5,}\.[a-z0-9_-]{4,}\.[a-z0-9_-]{8,}"#, "<redacted>"),
    ]

    static func mask(_ text: String, additionalPath: String = "") -> String {
        // Mask credentials first. A custom path that overlaps a key such
        // as "password" must never turn off recognition of its value.
        let safe = rules.reduce(text) { current, rule in
            current.replacingOccurrences(of: rule.0, with: rule.1, options: [.regularExpression, .caseInsensitive])
        }
        let path = additionalPath.isEmpty ? safe
            : safe.replacingOccurrences(of: additionalPath, with: "<redacted>", options: .literal)
        return path.replacingOccurrences(of: #"/(?:Users|home)/[^/\s'"\]}]+"#, with: "~", options: .regularExpression)
    }
}
