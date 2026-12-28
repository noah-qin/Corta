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
struct NativeInteractionTests {
    private func window() -> NSPanel {
        NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 230),
                styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    }

    @Test func interruptedSidebarDragEndsOnce() throws {
        let panel = window()
        let divider = TabContainerViewController.SidebarResizeDividerView(frame: .zero)
        panel.contentView?.addSubview(divider)
        var widths = [CGFloat]()
        var settled = 0
        divider.currentWidth = { 400 }
        divider.onDrag = { widths.append($0) }
        divider.onEndDrag = { settled += 1 }
        func mouse(_ kind: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: 80),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        divider.mouseDown(with: try mouse(.leftMouseDown, 220))
        for x in 120...219 { divider.mouseDragged(with: try mouse(.leftMouseDragged, CGFloat(x))) }
        #expect(widths.first == 500 && widths.last == 401 && settled == 0)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        divider.mouseUp(with: try mouse(.leftMouseUp, 205))
        #expect(settled == 1 && widths.count == 100)
        divider.mouseDown(with: try mouse(.leftMouseDown, 220))
        divider.mouseUp(with: try mouse(.leftMouseUp, 200))
        #expect(settled == 2 && widths.last == 420)
    }

    @Test func themeStepsFollowWallTimeAcrossRefreshRates() {
        let duration = AppearanceController.blendDuration
        let regular = (0...12).map { AppearanceController.blendProgress(elapsed: duration * Double($0) / 12) }
        let fast = (0...24).map { AppearanceController.blendProgress(elapsed: duration * Double($0) / 24) }
        #expect(regular == regular.sorted())
        #expect(regular.first == 0 && regular.last == 1 && regular[6] == 0.5)
        for index in regular.indices { #expect(regular[index] == fast[2 * index]) }
        #expect(AppearanceController.blendProgress(elapsed: duration * 3) == 1)
    }

    @Test func tabScrollStopsOutsideFadeAndSaturatesAtBothEdges() {
        let width: CGFloat = 480
        let fade = TabStripView.fadeWidth
        #expect(TabStripView.edgeVelocity(x: 0, width: width) == -480)
        #expect(TabStripView.edgeVelocity(x: width + 20, width: width) == 480)
        #expect(TabStripView.edgeVelocity(x: fade, width: width) == 0)
        #expect(TabStripView.edgeVelocity(x: width - fade, width: width) == 0)
        var previous: CGFloat = 500
        for x in stride(from: CGFloat.zero, through: fade, by: 0.25) {
            let left = TabStripView.edgeVelocity(x: x, width: width)
            let right = TabStripView.edgeVelocity(x: width - x, width: width)
            #expect(right == -left && right <= previous)
            previous = right
        }
    }

    @Test func tornWindowFitsNegativeAndStackedScreenCoordinates() {
        for area in [NSRect(x: -1920, y: 10, width: 1920, height: 1024),
                     NSRect(x: 85, y: 1120, width: 1100, height: 695)] {
            for size in [NSSize(width: 960, height: 540), NSSize(width: 2304, height: 1440)] {
                for x in [area.minX - 120, area.midX, area.maxX] {
                    for y in [area.minY, area.midY, area.maxY + 18] {
                        let result = TerminalWindowController.dropFrame(
                            size: size, topLeft: .init(x: x, y: y), in: area)
                        #expect(area.contains(result))
                    }
                }
            }
        }
    }

    @Test func repeatedPaletteFocusSkipsHiddenFields() throws {
        let panel = window()
        let root = try #require(panel.contentView)
        let field = NSSearchField(frame: root.bounds)
        root.addSubview(field)
        let hidden = NSSearchField(frame: root.bounds)
        hidden.isHidden = true
        root.addSubview(hidden)
        for _ in 0..<10 {
            panel.makeFirstResponder(nil)
            CommandPaletteController.focusSearch(in: panel, root: root)
            #expect(field.currentEditor() != nil && hidden.currentEditor() == nil)
        }
    }

    @Test func compositionNeverPublishesPinyinOrStaleResets() throws {
        let panel = window()
        let field = NSSearchField(frame: panel.contentView?.bounds ?? .zero)
        panel.contentView?.addSubview(field)
        var query = "old"
        let binding = Binding(get: { query }, set: { query = $0 })
        let coordinator = CommandSearchField(text: binding, prompt: "", size: 13).makeCoordinator()
        coordinator.synchronize(field)
        panel.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        let note = Notification(name: NSControl.textDidChangeNotification, object: field)
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: 0, length: 3))
        coordinator.controlTextDidChange(note)
        #expect(query == "old")
        query = ""
        coordinator.synchronize(field)
        #expect(coordinator.pendingExternal == "")
        query = "old"
        coordinator.synchronize(field)
        #expect(coordinator.pendingExternal == nil)
        editor.unmarkText()
        field.stringValue = "中"
        coordinator.controlTextDidChange(note)
        #expect(query == "中")
    }
}
