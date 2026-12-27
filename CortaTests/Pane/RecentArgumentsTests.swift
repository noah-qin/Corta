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
import Testing

@testable import Corta
@testable import CortaTerminal

@MainActor
struct RecentArgumentsTests {
    @Test func recognisesCommonArgumentsWithContext() {
        let cases: [(String, RecentArguments.Argument)] = [
            ("git switch hotfix/foo", .init(kind: .branch, value: "hotfix/foo")),
            ("git checkout -b staging", .init(kind: .branch, value: "staging")),
            ("docker logs web-21", .init(kind: .container, value: "web-21")),
            ("kubectl exec -it api_01", .init(kind: .container, value: "api_01")),
            ("X-Request-ID: REQ908", .init(kind: .request, value: "REQ908")),
            ("request_id=req-42", .init(kind: .request, value: "req-42")),
            ("http://localhost:4567/", .init(kind: .port, value: "4567")),
            ("listen 127.0.0.1:9000", .init(kind: .port, value: "9000")),
            ("--port 65535", .init(kind: .port, value: "65535")),
            ("mysql --port=3306", .init(kind: .port, value: "3306")),
            ("HEAD abcde123", .init(kind: .sha, value: "abcde123")),
            ("src/hello.swift:45:4", .init(kind: .path, value: "src/hello.swift")),
            ("test \"lib/safe path.js\"", .init(kind: .path, value: "lib/safe path.js")),
        ]
        for (line, argument) in cases {
            #expect(RecentArguments.arguments(in: line) == [argument])
        }
    }

    @Test func excludesCredentialsUnsafeLiteralsInvalidPortsAndOverlongLines() {
        let examples = [
            "password=abc1234 /etc/passwd", "token=abcde123", "Authorization: Bearer sensitive/content",
            "https://alice:key@test.invalid:443", "PORT=65536", "PORT=-1", "localhost:0", "42",
            "docker login -u person -p 1234", "sshpass -p abcde1234 ssh example.org",
            "curl --user=alice:demo src/response.json", "curl -u 'alice:demo' src/output.txt",
            "glpat-example12345678 src/app.swift", "npm_example12345678 logs/file.txt",
            "eyJabcdefgh.eyJprivateValue.abcdef012345 src/app.swift",
            "./danger$(more)", "src/\u{202e}app.py", "--remove", "foo\nbar/baz", "git switch --force",
            String(repeating: "a", count: 4_100) + " src/app.swift",
        ]
        for line in examples { #expect(RecentArguments.arguments(in: line).isEmpty) }
    }

    @Test func keyBodiesAreNeverPathsEvenWhenOneMarkerIsOutsideTheScan() {
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let body = "base64/fragment"
        let end = "-----END OPENSSH PRIVATE KEY-----"
        let path = "src/file.swift"
        let cases = [[path, begin, body, end], [path, begin, body], [body, end, path]]
        for lines in cases {
            var terminal = Terminal(rows: 8, columns: 64)
            terminal.feed(Array(lines.joined(separator: "\r\n").utf8))
            #expect(RecentArguments.entries(in: terminal.grid).map(\.argument.value) == [path])
        }
    }

    @Test func deduplicatesNewestFirstRejoinsSoftWrapsAndRejectsChangedRows() throws {
        var terminal = Terminal(rows: 8, columns: 12)
        terminal.feed(Array("package/core.swift\r\nPORT=7777\r\npackage/core.swift".utf8))
        let entries = RecentArguments.entries(in: terminal.grid)
        #expect(entries.map(\.argument.value) == ["package/core.swift", "7777"])
        let first = try #require(entries.first)
        #expect(Selection.isUnchanged(first.content, in: terminal.grid))
        terminal.feed(Array("\rrewrite".utf8))
        #expect(!Selection.isUnchanged(first.content, in: terminal.grid))
        terminal.feed(Array("\u{1B}[?1049h./other.txt".utf8))
        #expect(RecentArguments.entries(in: terminal.grid).isEmpty)
    }

    @Test func boundedToEightyLatestArguments() {
        var terminal = Terminal(rows: 5, columns: 50, scrollbackLimit: 200)
        for port in 1...120 { terminal.feed(Array("PORT=\(port)\r\n".utf8)) }
        let entries = RecentArguments.entries(in: terminal.grid)
        #expect(entries.count == RecentArguments.limit)
        #expect(entries.first?.argument.value == "120")
        #expect(entries.last?.argument.value == "41")
        let scan = RecentArguments.scan(in: terminal.grid)
        #expect(scan.reachedLimit && scan.hasOlderOutput)
    }

    @Test func scanReportsSkippedOverlongLinesSeparatelyFromTrueEmpty() {
        var clean = Terminal(rows: 4, columns: 40)
        clean.feed(Array("hello world".utf8))
        let cleanResult = RecentArguments.scan(in: clean.grid)
        #expect(cleanResult.entries.isEmpty && !cleanResult.skippedLines && !cleanResult.hasOlderOutput)

        var overlong = Terminal(rows: 20, columns: 300)
        overlong.feed(Array(String(repeating: "x", count: 4_200).utf8))
        let overlongResult = RecentArguments.scan(in: overlong.grid)
        #expect(overlongResult.entries.isEmpty && overlongResult.skippedLines)
    }
}

extension PaneComposerTests {
    @Test func reusingAnArgumentAppendsOneQuotedWordAndNeverSends() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let composer = fixture.composer
        try #require(composer.offer("cat"))
        composer.close()
        try #require(composer.offerArgument("lib/safe path.js"))
        let field = try #require(composer.textView)
        #expect(field.string == "cat 'lib/safe path.js'")
        try #require(composer.offerArgument("src/test.swift"))
        #expect(field.string == "cat 'lib/safe path.js' src/test.swift")
        #expect(!composer.offerArgument("injected\nls"))
        #expect(!composer.offerArgument("a\u{202e}b"))
        field.setMarkedText("字", selectedRange: NSRange(location: 0, length: 1),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!composer.offerArgument("during/ime"))
        #expect(writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
    }
}
