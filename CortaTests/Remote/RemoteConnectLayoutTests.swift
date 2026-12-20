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

// Each case hosts and renders several panels on the main actor. Keep
// only one case in flight so other suites can service their UI tasks.
@MainActor
@Suite(.serialized)
struct RemoteConnectLayoutTests {
    @Test("the host viewport starts below the heading at every scroll offset", arguments: [0, 3, 6])
    func headingOutsideScrollView(recentCount: Int) throws {
        let names = (1...6).map { "ui01-check-\($0).example" }
        let card = RemoteConnectSuggestionList(
            recents: names.prefix(recentCount).map { .recent(SSHTarget(host: $0)) },
            aliases: names.dropFirst(recentCount).map { .alias($0) },
            hiddenGitHosts: [], picked: nil, onPick: { _ in }, onConnect: {}, onForget: { _ in })
        let host = NSHostingView(rootView: card.frame(width: 484, height: 144))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 484, height: 144),
                            styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        let scrolls = scrollViews(in: host)
        try #require(scrolls.count == 1)
        let scroll = scrolls[0]
        let clip = scroll.contentView
        // A pinned header can look opaque in a bitmap and still let text
        // show through live glass. Check the actual AppKit clipping region.
        for offset: CGFloat in [0, 18, 36, 72, 91, 108, 0] {
            clip.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(clip)
            host.layoutSubtreeIfNeeded()
            let viewport = clip.convert(clip.bounds, to: host)
            try #require(viewport.minY == 36)
            #expect(viewport.maxY == 144)
            #expect(abs(clip.bounds.minY - offset) <= 1)
        }
    }

    @Test("both sources share a fixed heading above two host rows")
    func twoSections() {
        let card = RemoteConnectSuggestionList(
            recents: [.recent(SSHTarget(host: "recent.example"))], aliases: [.alias("alias.example")],
            hiddenGitHosts: [], picked: nil, onPick: { _ in }, onConnect: {}, onForget: { _ in })
        let host = NSHostingView(rootView: card.frame(width: 472))
        #expect(host.fittingSize.height == 108)
    }

    @Test("Recent yields space to Advanced but keeps up to three rows below the heading", arguments: [1, 6])
    func recentHeight(count: Int) {
        let recents = (1...count).map { RemoteConnectForm.Suggestion.recent(SSHTarget(host: "host-\($0).example")) }
        let card = RemoteConnectSuggestionList(
            recents: recents, aliases: [], hiddenGitHosts: [], picked: nil,
            onPick: { _ in }, onConnect: {}, onForget: { _ in })
        let hosting = NSHostingController(rootView: card)
        for height: CGFloat in [40, 100, 280] {
            let size = hosting.sizeThatFits(in: CGSize(width: 472, height: height))
            #expect(size.height == (count == 1 ? 72 : min(216, max(144, height))))
        }
    }

    @Test("Advanced reveals a full-sized field from the top and removes it when closed")
    func advancedDisclosure() throws {
        let field = NSTextField()
        let host = NSHostingView(rootView: disclosure(1, field: field))
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let expanded = field.convert(field.bounds, to: host)
        try #require(expanded.height > 0)
        try #require(expanded.minY >= 40 && expanded.maxY <= 70)
        for progress: CGFloat in [0.5, 0.25, 0.75, 0] {
            host.rootView = disclosure(progress, field: field)
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height == 40 + 120 * progress)
            if progress == 0 {
                #expect(!field.isDescendant(of: host))
            } else {
                try #require(field.isDescendant(of: host))
                #expect(field.convert(field.bounds, to: host) == expanded)
            }
        }
    }

    private func disclosure(_ progress: CGFloat, field: NSTextField) -> some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 40)
            RemoteConnectDisclosure(progress: progress) {
                Field(view: field)
                    .frame(height: 30)
                    .frame(height: 120, alignment: .top)
            }
        }
        .frame(width: 400)
    }

    private struct Field: NSViewRepresentable {
        let view: NSTextField
        func makeNSView(context: Context) -> NSTextField { view }
        func updateNSView(_ view: NSTextField, context: Context) {}
    }

    @Test(
        "only the host list scrolls, even with Advanced expanded",
        arguments: [720, 545, 365, 145, nil] as [Int?], [1, 6]
    )
    func bottomEdge(sheetHeight: Int?, count: Int) async throws {
        for mode in [RemoteConnectMode.ssh, .sftp] {
            let closed = try await layout(height: sheetHeight, count: count, mode: mode, expanded: false)
            let open = try await layout(height: sheetHeight, count: count, mode: mode, expanded: true)
            #expect(open.card.height <= closed.card.height)
            #expect(abs(open.actionHeight - closed.actionHeight) <= 1)
            if sheetHeight == 545, count == 6, mode == .ssh {
                // The list takes up the entire change in height on a typical terminal.
                #expect(open.card.height < closed.card.height)
                #expect(open.height == closed.height)
                #expect(open.height == 545)
                #expect(abs(open.card.maxY - closed.card.maxY) <= 0.5)
            }
        }
    }

    @Test("Terminal and Files share the same fitting size without suggestions",
          arguments: [340, 400, 520], [false, true])
    func modeSwitchSize(width: Int, expanded: Bool) {
        let size = CGSize(width: width, height: 660)
        func measure(_ mode: RemoteConnectMode) -> CGSize {
            let form = RemoteConnectForm(
                mode: mode, modeSelection: .constant(mode), fields: .constant(SSHTargetFields()),
                inNewWindow: .constant(true), sheetSize: size, loadAliases: { ([], []) },
                onCancel: {}, onConnect: {}, showsAdvanced: expanded)
            return NSHostingView(rootView: form.frame(width: size.width).fixedSize()).fittingSize
        }
        let terminal = measure(.ssh)
        let files = measure(.sftp)
        #expect(terminal.height > 0 && terminal.height < size.height)
        #expect(terminal == files)
    }

    @Test("switching mode keeps the host viewport and actions in place",
          arguments: [400, 520], [false, true])
    func modeSwitchLayout(width: Int, expanded: Bool) async throws {
        let terminal = try await layout(height: 660, count: 6, mode: .ssh, expanded: expanded, width: width)
        let files = try await layout(height: 660, count: 6, mode: .sftp, expanded: expanded, width: width)
        #expect(terminal.height == files.height)
        #expect(terminal.card == files.card)
    }

    @Test("a short sheet leaves room for the port error, three suggestions and the buttons")
    func portError() async throws {
        let open = try await layout(height: 365, count: 6, mode: .ssh, expanded: true)
        let invalid = try await layout(height: 365, count: 6, mode: .ssh, expanded: true, port: "65536")
        #expect(invalid.card.height == 144)
        #expect(invalid.height > open.height)
        #expect(abs(invalid.actionHeight - open.actionHeight) <= 1)
    }

    @Test("a narrow sheet stacks the port below the user without sacrificing recent hosts")
    func narrowSheet() async throws {
        let wide = try await layout(height: 365, count: 6, mode: .ssh, expanded: true)
        let narrow = try await layout(height: 365, count: 6, mode: .ssh, expanded: true, width: 400)
        #expect(narrow.height > wide.height)
        #expect(narrow.card.height == wide.card.height)
    }

    private struct Layout {
        let height: CGFloat
        let card: NSRect
        var actionHeight: CGFloat { height - card.maxY }
    }

    private func layout(
        height: Int?, count: Int, mode: RemoteConnectMode, expanded: Bool, port: String = "", width: Int = 520
    ) async throws -> Layout {
        let names = (1...count).map { "ui01-check-\($0).example" }
        let form = RemoteConnectForm(
            mode: mode, modeSelection: .constant(mode),
            fields: .constant(SSHTargetFields(host: "ui01-check", port: port)),
            inNewWindow: .constant(false), sheetSize: height.map { CGSize(width: width, height: $0) },
            loadAliases: { (names, []) }, onCancel: {}, onConnect: {}, showsAdvanced: expanded)
        let host = NSHostingView(rootView: form.frame(width: CGFloat(width)).fixedSize()
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 720),
                             styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: mode == .ssh ? .aqua : .darkAqua)
        window.contentView = host
        await waitUntil("the suggestions in the hidden Connect form") {
            host.layoutSubtreeIfNeeded()
            return !scrollViews(in: host).isEmpty
        }
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let scrolls = scrollViews(in: host)
        try #require(scrolls.count == 1)
        let scroll = scrolls[0]
        let rows = try #require(scroll.documentView)
        let viewport = scroll.convert(scroll.bounds, to: host)
        let frame = NSRect(x: viewport.minX, y: viewport.minY - 36,
                           width: viewport.width, height: viewport.height + 36)
        #expect(viewport.height <= 180)
        if count == 6 { #expect(viewport.height >= 108) }
        #expect((rows.bounds.height > scroll.contentSize.height) == (count == 6))
        if count == 1 { #expect(viewport.height == 36) }
        if count == 6, height == nil || height == 720 { #expect(viewport.height == 180) }

        let bottom = rows.isFlipped ? max(0, rows.bounds.height - scroll.contentSize.height) : 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        #expect(abs(scroll.contentView.bounds.minY - bottom) <= 1)
        #expect(scroll.convert(scroll.bounds, to: host) == viewport)
        try #require(host.bounds.maxY - frame.maxY >= 40, "room for the action bar")
        try checkRim(frame, in: host)
        return Layout(height: host.bounds.height, card: frame)
    }

    // Glass itself needs the window compositor. The inset stroke should
    // still draw across the flat part of the rim in a cached view.
    private func checkRim(_ frame: NSRect, in host: NSView) throws {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        let bottom = Int((frame.maxY * scale).rounded())
        let inset = RemoteConnectForm.cardRadius + 4
        let left = Int((frame.minX + inset) * scale)
        let right = Int((frame.maxX - inset) * scale)
        let band = (bottom - Int(2 * scale))...bottom
        let continuous = (left...right).allSatisfy { x in
            let inside = bitmap.colorAt(x: x, y: bottom - Int(4 * scale))
            return band.contains { bitmap.colorAt(x: x, y: $0) != inside }
        }
        #expect(continuous, "the line between the lower corners must be visible")
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found = [NSScrollView]()
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for child in view.subviews { found += scrollViews(in: child) }
        return found
    }
}
