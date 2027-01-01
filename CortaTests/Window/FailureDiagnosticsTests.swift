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
import Testing

@testable import Corta

@MainActor
struct FailureDiagnosticsTests {
    private func failure(_ lines: [String], columns: Int = 42) throws -> (terminal: Terminal, record: CommandRecord) {
        var terminal = Terminal(rows: 12, columns: columns, scrollbackLimit: 1_000)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ test secret\r\n\u{1B}]133;C\u{7}".utf8))
        for line in lines { terminal.feed(Array("\(line)\r\n".utf8)) }
        terminal.feed(Array("\u{1B}]133;D;1\u{7}\u{1B}]133;A\u{7}$ after.swift:7:9".utf8))
        return (terminal, try #require(terminal.commandRecords.records.first))
    }

    @Test func deduplicatesWrappedCompilerMessagesAndMasksContextWithinOneCommand() throws {
        let swift = "src/app.swift:2:3: error: bad"
        let (terminal, record) = try failure([
            swift, "a.ts(3,7): error TS1", "  File \"app.py\", line 11, in run", swift,
            "token=abcde123", "panic: bad request",
        ], columns: 24)
        let entries = FailureDiagnostics(grid: terminal.grid, record: record).entries
        #expect(entries.count == 4)
        let first = try #require(entries.first { $0.reference?.path == "src/app.swift" })
        #expect(first.count == 2 && first.reference?.line == 2 && first.reference?.column == 3)
        #expect(first.context.contains("token=<redacted>"))
        #expect(entries.contains { $0.reference?.path == "a.ts" && $0.reference?.column == 7 })
        #expect(entries.contains { $0.reference?.path == "app.py" && $0.reference?.line == 11 })
        #expect(entries.contains { $0.reference == nil && $0.message == "panic: bad request" })
        for entry in entries {
            #expect(!entry.context.contains("secret"))
            #expect(!entry.context.contains("abcde123"))
            #expect(!entry.context.contains("after.swift"))
        }
    }

    @Test func commandContinuationsWithoutAnOutputBoundaryAreNeverDiagnostics() throws {
        var terminal = Terminal(rows: 8, columns: 72)
        let command = "\u{1B}]133;A\u{7}$ test\r\nerror: private command continuation\r\n\u{1B}]133;D;1\u{7}"
        terminal.feed(Array(command.utf8))
        let record = try #require(terminal.commandRecords.records.first)
        #expect(record.didFail && record.outputStartRow == nil)
        #expect(FailureDiagnostics(grid: terminal.grid, record: record).entries.isEmpty)
        var sameRow = record
        sameRow.outputStartRow = record.promptRow
        #expect(FailureDiagnostics(grid: terminal.grid, record: sameRow).entries.isEmpty)
    }

    @Test func excludesURLsInvalidLocationsAndUnsuccessfulLookups() throws {
        let (terminal, record) = try failure([
            "https://example.test/foo.rs:7:8", "bad.swift:0:3", "bad.swift:3:0", "localhost:8790",
            "1.2.3:4", "app.ts(0,0):", "File \"app.py\", line 0", "bad\u{202e}.swift:2:3",
        ])
        #expect(FailureDiagnostics(grid: terminal.grid, record: record).entries.isEmpty)
        let other = try failure(["src/a.go:7:2: panic"])
        var success = other.record
        success.exitStatus = 0
        #expect(FailureDiagnostics(grid: other.terminal.grid, record: success).entries.isEmpty)
    }

    @Test func duplicateBeyondTheHundredthGroupStillCounts() throws {
        let messages = (1...100).map { "src/app.swift:\($0):1: error" }
        let sample = try failure([messages[99]] + messages)
        let report = FailureDiagnostics(grid: sample.terminal.grid, record: sample.record)
        #expect(report.entries.count == 100)
        #expect(report.entries.last?.count == 2)
        #expect(!report.isPartial)
    }

    @Test func distinguishesOmittedErrorsFromACompleteReport() throws {
        let sample = try failure((1...101).map { "file.c:\($0):2: error: bad" })
        let report = FailureDiagnostics(grid: sample.terminal.grid, record: sample.record)
        #expect(report.isPartial && report.entries.count == 100)
        #expect(report.entries.first?.reference?.line == 2)

        let longLine = "error: " + String(repeating: "x", count: 4_090)
        let wrapped = try failure([longLine, "src/main.rs:8:4: error: retained"], columns: 28)
        let filtered = FailureDiagnostics(grid: wrapped.terminal.grid, record: wrapped.record)
        #expect(filtered.isPartial && filtered.entries.count == 1)
        #expect(filtered.entries.first?.reference?.line == 8)
        #expect(filtered.entries.first?.context == "src/main.rs:8:4: error: retained")
    }

    @Test func refusesChangedSourceAndLimitsLargeReports() throws {
        let sample = try failure(["src/app.swift:2:3: error"])
        var terminal = sample.terminal
        let entries = FailureDiagnostics(grid: terminal.grid, record: sample.record).entries
        let entry = try #require(entries.first)
        #expect(Selection.isUnchanged(entry.content, in: terminal.grid))
        terminal.feed(Array("\u{1B}[2;1Hchanged".utf8))
        #expect(!Selection.isUnchanged(entry.content, in: terminal.grid))
        let large = try failure((1...140).map { "src/app.swift:\($0):1: error" })
        let report = FailureDiagnostics(grid: large.terminal.grid, record: large.record)
        #expect(report.entries.count == FailureDiagnostics.limit)
        #expect(report.entries.last?.reference?.line == 140)
    }

    @Test func agentDraftGetsOnlyTheReviewedMaskedExcerpt() throws {
        let (terminal, record) = try failure([
            "unrelated earlier content", "token=abcde123", "file.swift:7:4: error: missing declaration",
            "  let value", "unrelated later content",
        ])
        let items = FailureDiagnostics(grid: terminal.grid, record: record).entries
        let entry = try #require(items.first)
        let payload = try #require(entry.agentPayload(paneName: "Build", status: 1))
        #expect(payload.fencedBody.contains(entry.context))
        #expect(payload.text.contains("exit 1"))
        #expect(payload.text.contains("token=<redacted>"))
        for hidden in ["abcde123", "unrelated", "$ test secret", "after.swift"] {
            #expect(!payload.text.contains(hidden))
        }
    }

    @Test func editorDestinationUsesTheLaunchDirectoryAndRequiresTheMatchingRemoteHost() throws {
        let (terminal, source) = try failure(["lib/main.rs:17:6: error"])
        let entry = try #require(FailureDiagnostics(grid: terminal.grid, record: source).entries.first)
        var reference = try #require(entry.reference)
        var record = source
        record.workingDirectory = "/tmp/project"
        let local = DiagnosticOrigin(record: record, state: .local, currentHost: nil)
        let destination = try #require(local.destination(for: reference))
        #expect(destination.title(for: reference).hasSuffix("/project/lib/main.rs:17:6"))
        record.host = "build-box"
        let remote = PaneRemoteState.remote(host: "build-box", directory: "/srv", provenance: .osc7)
        let match = DiagnosticOrigin(record: record, state: remote, currentHost: "build-box")
        #expect(match.destination(for: reference) == nil)
        reference.path = "/srv/lib/main.rs"
        #expect(DiagnosticOrigin(record: record, state: .local, currentHost: nil).destination(for: reference) == nil)
        let mismatch = DiagnosticOrigin(record: record, state: remote, currentHost: "other")
        #expect(mismatch.destination(for: reference) == nil)
        let resolved = try #require(match.destination(for: reference))
        #expect(resolved.title(for: reference) == "build-box:/srv/lib/main.rs:17:6")
    }

    @Test func missingDirectoryOrUnknownRemoteOriginRefusesToGuessAnEditorPath() throws {
        let (terminal, source) = try failure(["lib/main.rs:17:6: error"])
        let entry = try #require(FailureDiagnostics(grid: terminal.grid, record: source).entries.first)
        let reference = try #require(entry.reference)

        var noDir = source
        noDir.workingDirectory = nil
        #expect(DiagnosticOrigin(record: noDir, state: .local, currentHost: nil).destination(for: reference) == nil)

        var withDir = source
        withDir.workingDirectory = "/tmp/project"
        var tilde = reference
        tilde.path = "~other/file.rs"
        #expect(DiagnosticOrigin(record: withDir, state: .local, currentHost: nil).destination(for: tilde) == nil)

        var abs = reference
        abs.path = "/srv/lib/main.rs"
        for state in [PaneRemoteState.remoteUnknown(provenance: .foregroundProcess), .unknown] {
            #expect(DiagnosticOrigin(record: withDir, state: state, currentHost: nil).destination(for: abs) == nil)
        }
    }
}
