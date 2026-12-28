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
import SwiftUI
import Testing

@testable import Corta

@MainActor
struct CopyActionTests {
    @Test func guideDistinguishesFixedExamplesAndInvokesTheChosenAction() {
        let start = "corta sim record start --udid <id>"
        let stop = "corta sim record stop --udid <id>"
        var copied: [String] = []
        let first = SimulatorOnboardingSheet.copyButton(for: start) { copied.append(start) }
        let second = SimulatorOnboardingSheet.copyButton(for: stop) { copied.append(stop) }
        #expect(first.help.contains(L10n.text("simulator.guide.copyCommand")))
        #expect(first.help.contains(start))
        #expect(second.help.contains(stop))
        #expect(first.help != second.help)
        second.action()
        #expect(copied == [stop])
        checkTarget(second)
    }

    @Test func resultActionsDistinguishPanesWithoutRepeatingTerminalData() {
        let first = WorkspaceResultActions(offset: 0)
        let second = WorkspaceResultActions(offset: 1)
        let copy = first.copyButton(copying: false) {}
        let next = second.copyButton(copying: false) {}
        let waiting = second.copyButton(copying: true) {}
        #expect(copy.help == L10n.format("workspaceFind.copyResultOutput", 1))
        #expect(copy.help != next.help)
        #expect(second.revealHint == L10n.format("workspaceFind.revealResult", 2))
        #expect(second.revealHint != first.revealHint && second.revealHint != next.help)
        #expect(waiting.help == next.help && waiting.disabled && !next.disabled)
        checkTarget(copy)
        checkTarget(waiting)
    }

    private func checkTarget(_ button: CortaContentIconButton) {
        let size = NSHostingView(rootView: button).fittingSize
        #expect(size.width >= 28 && size.height >= 28)
    }
}
