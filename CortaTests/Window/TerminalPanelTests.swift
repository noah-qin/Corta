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
import SwiftUI
import Testing

@testable import Corta

@MainActor
func recordHiddenWindow(_ sheet: NSWindow, named name: String) throws {
    guard ProcessInfo.processInfo.environment["CORTA_SHOTS"] != nil else { return }
    try #require(!sheet.isVisible)
    let view = try #require(sheet.contentView)
    view.layoutSubtreeIfNeeded()
    sheet.displayIfNeeded()
    let frame = view.superview ?? view
    let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    // A hidden sheet has no compositor behind its translucent material.
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    frame.effectiveAppearance.performAsCurrentDrawingAppearance {
        NSColor.windowBackgroundColor.setFill()
        frame.bounds.fill()
        frame.displayIgnoringOpacity(frame.bounds, in: context)
    }
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    Attachment.record(png, named: "\(name).png")
}

@MainActor
@Suite(.serialized)
struct TerminalPanelTests {
    @Test func quickJumpRetainsTheSelectedWorktreeWhenFiltering() throws {
        let model = QuickJump(entries: [
            .init(title: "API", detail: "Build · swift test", symbol: "terminal",
                  action: .focus(pane: UUID(), session: UUID()), branch: "main", root: "~/Projects/api"),
            .init(title: "API", detail: "Fix login · zsh", symbol: "terminal",
                  action: .focus(pane: UUID(), session: UUID()), branch: "fix/login", root: "~/Projects/api-login"),
            .init(title: "Web", detail: "Preview · pnpm dev", symbol: "terminal",
                  action: .focus(pane: UUID(), session: UUID())),
            .init(title: "Docs", detail: "~/Projects/docs", symbol: "folder", action: .directory("~/Projects/docs")),
        ])
        let panel = QuickJumpPanel(model: model)
        defer { panel.close() }
        model.move(1)
        let selected = try #require(model.selection)
        try recordHiddenWindow(panel, named: "jump")
        model.onlyWorktrees = true
        #expect(model.rows.count == 2 && model.selection == selected)
        model.query = "login"
        #expect(model.rows.count == 1 && model.selection == selected)
        #expect(!panel.isVisible)
    }

    @Test func inspectAndJumpFitAlongsideRefresh() throws {
        var session = Terminal()
        session.feed(Array("\u{1B}]133;A\u{7}$ test\r\n\u{1B}]133;C\u{7}error\r\n\u{1B}]133;D;1\u{7}".utf8))
        let panel = RecentFailuresPanel()
        defer { panel.close() }
        var failures = RecentFailures()
        let other = NSObject()
        failures.include(session.recentCommands, source: .init(
            pane: UUID(), generation: 1, session: ObjectIdentifier(other)), breadcrumb: "Dev › Build › Pane 1")
        failures.include(session.recentCommands, source: .init(
            pane: UUID(), generation: 1, session: ObjectIdentifier(panel)), breadcrumb: "Search › Build › Pane 1")
        panel.selection.refresh(failures)
        let first = try #require(panel.selection.current)
        try #require(failures.rows.count == 2)
        #expect(failures.rows[0].id != failures.rows[1].id)
        #expect(first.id == failures.rows[0].id)
        let host = try #require(panel.contentViewController as? NSHostingController<RecentFailuresView>)
        for size in [RecentFailuresPanel.minimumSize, RecentFailuresPanel.initialSize] {
            let needed = host.sizeThatFits(in: NSSize(width: size.width, height: 1))
            #expect(needed.width <= size.width && needed.height <= size.height)
        }
        try recordHiddenWindow(panel, named: "failures")
        #expect(!panel.isVisible)
    }

    @Test func workspaceSearchPanelClearsASelectionOnFilterChange() async throws {
        let host = SearchTestHost()
        host.print("Sources/API.swift:82: error: unexpected result\n")
        host.print("Sources/Login.swift:17: error: missing argument\n")
        let panel = WorkspaceSearchPanel(scope: TestWorkspaceSearchScope(host), name: "API")
        defer { panel.close() }
        let search = panel.search
        search.query = "error"
        search.allWindows = true
        search.start()
        await search.task?.value
        try #require(search.rows.count == 2 && search.current != nil)
        try recordHiddenWindow(panel, named: "workspace-search")
        search.output = .failed
        #expect(search.rows.isEmpty && search.current == nil)
        #expect(!panel.isVisible)
    }
}
