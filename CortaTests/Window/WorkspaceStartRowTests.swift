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
struct WorkspaceStartRowTests {
    @Test(arguments: [false, true])
    func startMenuKeepsItsNameAndKeyboardTargetWithoutGlass(_ confirmed: Bool) throws {
        let pane = WorkspaceCapture.Pane(
            id: UUID(), live: ObjectIdentifier(NSObject.self), session: nil, priorID: nil,
            imported: false, localOverride: false, pending: nil, proposal: .init(local: "/fixture"), focused: false)
        let place = WorkspaceReview.Place(tabID: UUID(), index: 0, title: "Fixture", ordinal: 1, frame: .zero)
        let row = WorkspaceReview.Row(pane: pane, place: place, choice: confirmed ? pane.proposal.start : nil)
        let view = WorkspaceStartRow(row: .constant(row), reveal: {}, chooseFolder: { _ in })
        let host = NSHostingView(rootView: view)
        host.setFrameSize(NSSize(width: 480, height: 160))
        let panel = NSPanel(contentRect: host.bounds, styleMask: .titled, backing: .buffered, defer: false)
        defer { panel.close() }
        panel.contentView = host
        panel.layoutIfNeeded()

        let button = try #require(startMenu(in: host))
        #expect(button.bezelStyle == .push)
        #expect(button.isBordered == !confirmed)
        #expect(button.canBecomeKeyView && button.pullsDown)
        #expect(button.cell?.accessibilityLabel() == L10n.text("workspace.choose") + " · " + place.label)
        #expect(button.itemTitles.contains(L10n.text("workspace.useCurrent")))
    }

    private func startMenu(in view: NSView) -> NSPopUpButton? {
        if let button = view as? NSPopUpButton { return button }
        for child in view.subviews {
            if let button = startMenu(in: child) { return button }
        }
        return nil
    }
}
