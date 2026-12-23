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
import CortaTerminal
import Testing

@testable import Corta

extension WorkspaceReviewTests {
    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func onlyUserTitlesAndLaunchKindsSurvive() async throws {
        try prepare()
        defer { clean() }
        let source = await development()
        defer { close(source) }
        source.tabs[0].customTitle = nil
        let children = source.tabs[0].split.panesInLayoutOrder
        let host = try #require(SSHTarget(key: "fixture@private.invalid:2222"))
        children[0].preset = SSHDestination.preset(for: host)
        var preset = Preset(name: "sensitive-preset")
        preset.shell = "/usr/bin/ssh"
        preset.arguments = ["other.invalid"]
        preset.environment = ["HIDDEN": "environment-marker"]
        children[1].preset = preset
        _ = children[2].session?.write(Array("printf '\\033]0;forged-title\\007'\n".utf8))
        let saved = try await save(source)
        #expect(saved.tabs[0].customTitle == nil && saved.tabs[1].customTitle == "Docs")
        #expect(saved.panes.map(\.start.kind) == [.remote, .preset, .local, .local])
        #expect(saved.panes.prefix(2).allSatisfy { $0.start.directory == nil })
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for token in ["private.invalid", "sensitive-preset", "other.invalid", "/usr/bin/ssh",
                      "environment-marker", "HIDDEN", "forged-title"] {
            #expect(!text.contains(token))
        }
    }

    @Test func unknownDirectoriesAndUntrustedPathsHaveNoDefault() {
        for path in [nil, "relative", "/tmp/a\nb", "/tmp/a\u{202E}b"] as [String?] {
            let proposal = WorkspaceCapture.Proposal(local: path)
            #expect(proposal.kind == .local && proposal.start == nil)
        }
    }

    @Test func diagramFramesPutTheFirstRowPaneOnTop() {
        let rows = WorkspaceShape.split(false, 0.5, .leaf, .leaf)
        let frames = rows.frames(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(frames.count == 2)
        #expect(frames[0].minY == 0 && frames[1].minY == 50)
        let columns = WorkspaceShape.split(true, 0.5, .leaf, .leaf)
        let sides = columns.frames(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(sides[0].minX == 0 && sides[1].minX == 50)
    }
}
