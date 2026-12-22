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

@MainActor
struct WindowToolbarTests {
    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
    func startingAReaderKeepsTheBadgeInTheToolbar() throws {
        let controller = TerminalWindowController(setup: .init())
        defer {
            controller.tabs.forEach { $0.split.teardown() }
            controller.window?.close()
        }
        let split = try #require(controller.selectedTab?.split)
        let pane = try #require(split.focusedPane)
        let badge = pane.inputSourceIndicator.view
        var config = Configuration()
        config.inputSourceIndicator = .always
        config.inputSourceIndicatorPosition = .toolbar
        split.placeInputSourceIndicator(from: pane, configuration: config)
        try #require(badge.superview === controller.inputSourceToolbarHost)

        // The toolbar can be installed before a delayed reader starts.
        // A synchronous rebuild exercises the same callback installation.
        pane.rebuildPane(strictRespawn: false)
        try #require(pane.isOperable)
        #expect(badge.superview === controller.inputSourceToolbarHost)
        config.inputSourceIndicatorPosition = .prompt
        split.placeInputSourceIndicator(from: pane, configuration: config)
        #expect(badge.superview === pane.terminalView)
        #expect(badge.autoresizingMask.isEmpty)
        config.inputSourceIndicatorPosition = .toolbar
        split.placeInputSourceIndicator(from: pane, configuration: config)
        #expect(badge.superview === controller.inputSourceToolbarHost)
    }

    @Test func switchingTabsAndInputBadgesDoesNotMutateAnotherToolbar() throws {
        let a = TerminalWindowController(setup: .init())
        let b = TerminalWindowController(setup: .init())
        defer {
            for controller in [a, b] {
                controller.tabs.forEach { $0.split.teardown() }
                controller.window?.close()
            }
        }
        let first = try #require(a.window?.toolbar)
        let other = try #require(b.window?.toolbar)
        #expect(first.identifier != other.identifier)
        let split = try #require(a.selectedTab?.split)
        let pane = try #require(split.focusedPane)
        let original = other.items.map(\.itemIdentifier)
        var config = Configuration()
        config.inputSourceIndicatorPosition = .toolbar
        for _ in 0..<3 {
            config.inputSourceIndicator = .always
            split.placeInputSourceIndicator(from: pane, configuration: config)
            #expect(first.items.filter { $0.itemIdentifier == .cortaInputSource }.count == 1)
            #expect(other.items.map(\.itemIdentifier) == original)
            config.inputSourceIndicator = .off
            split.placeInputSourceIndicator(from: pane, configuration: config)
            #expect(!first.items.contains { $0.itemIdentifier == .cortaInputSource })
            #expect(other.items.map(\.itemIdentifier) == original)
        }
    }
}
