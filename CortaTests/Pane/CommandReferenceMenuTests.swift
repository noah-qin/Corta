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
import Testing

@testable import Corta
import CortaTerminal

/// The Shell menu's file-reference item. The answer is a cached scan, not a
/// walk of the command's output on the thread that validates the menu.
@Suite("Command reference menu")
@MainActor
struct CommandReferenceMenuTests {
    private let range = SelectionRange(
        anchor: SelectionPoint(row: 1, column: 0), head: SelectionPoint(row: 1, column: 8))

    private func reference() -> FileReferenceDetection.Reference {
        FileReferenceDetection.Reference(path: "main.swift", line: 4, range: range)
    }

    private func enabled(
        operable: Bool = true, host: Bool = true, output: Bool = true,
        probe: CommandReferenceProbe? = nil, commandID: Int = 7, endRow: Int = 20,
        lookup: PanePointer.ReferenceLookup? = nil
    ) -> Bool {
        PaneShellIntegration.commandReferenceItemEnabled(
            available: operable && host, hasOutput: output, probe: probe,
            key: .init(commandID: commandID, endRow: endRow), lookup: lookup)
    }

    @Test func anUnscannedCommandStaysEnabledWithoutReadingItsOutput() {
        #expect(enabled())
        #expect(enabled(probe: CommandReferenceProbe(
            key: .init(commandID: 7, endRow: 19), reference: nil)))
    }

    @Test func aFinishedScanWithNothingToOpenDisablesTheItem() {
        let probe = CommandReferenceProbe(key: .init(commandID: 7, endRow: 20), reference: nil)
        #expect(!enabled(probe: probe, lookup: .resolved(nil)))
    }

    @Test func aReferenceStillBeingCheckedStaysEnabled() {
        let probe = CommandReferenceProbe(key: .init(commandID: 7, endRow: 20), reference: reference())
        #expect(enabled(probe: probe, lookup: .pending(path: "/tmp/main.swift")))
    }

    @Test func aReferenceKnownNotToOpenDisablesTheItem() {
        let probe = CommandReferenceProbe(key: .init(commandID: 7, endRow: 20), reference: reference())
        #expect(!enabled(probe: probe, lookup: .resolved(nil)))
        let open = PanePointer.ResolvedFileReference(
            url: URL(fileURLWithPath: "/tmp/main.swift"), line: 4, column: nil, range: range)
        #expect(enabled(probe: probe, lookup: .resolved(.local(open))))
    }

    @Test func anInoperablePaneOrEmptyOutputIsDisabled() {
        #expect(!enabled(operable: false))
        #expect(!enabled(host: false))
        #expect(!enabled(output: false))
    }
}
