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

extension WorkspaceRecoveryTests {
    private func key(
        _ code: UInt16, in window: NSWindow, backwards: Bool = false,
        repeated: Bool = false, type: NSEvent.EventType = .keyDown
    ) throws -> NSEvent {
        let text = code == 48 ? "\t" : (code == 36 ? "\r" : "\u{3}")
        return try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: backwards ? [.shift] : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
    }

    @Test func pendingFolderCardAsksOnlyForAFolder() throws {
        let controller = open(record(pane(.chooseDirectory, focus: true)))
        defer { close(controller) }
        let card = try #require(controller.selectedTab?.split.focusedPane?.workspaceRecovery.card)
        var identifiers: [String] = []
        func collect(_ view: NSView) {
            let identifier = view.accessibilityIdentifier()
            if !identifier.isEmpty { identifiers.append(identifier) }
            view.subviews.forEach(collect)
        }
        collect(card)
        #expect(identifiers.contains("workspace.chooseFolder"))
        #expect(!identifiers.contains("workspace.homeOnce"))
        #expect(card.primary?.accessibilityIdentifier() == "workspace.chooseFolder")
    }

    @Test func cardNavigationSkipsTheInternalKeyLoopOfEachButton() throws {
        let controller = open(record(pane(remote, focus: true)))
        defer { close(controller) }
        let window = try #require(controller.window)
        let card = try #require(controller.selectedTab?.split.focusedPane?.workspaceRecovery.card)
        let primary = try #require(card.primary)
        let tab = try key(48, in: window)
        let back = try key(48, in: window, backwards: true)
        // AppKit can insert a hosting view ahead of our next action.
        let child = NSView()
        primary.addSubview(child)
        primary.nextKeyView = child
        for name in ["local", "details", "connect"] {
            window.sendEvent(tab)
            #expect((window.firstResponder as? NSButton)?.accessibilityIdentifier() == "workspace." + name)
        }
        for name in ["details", "local", "connect"] {
            window.sendEvent(back)
            #expect((window.firstResponder as? NSButton)?.accessibilityIdentifier() == "workspace." + name)
        }
        #expect(window.firstResponder === primary)
    }

    private func checkPrimaryGlass(_ button: NSButton) {
        #expect(button.bezelStyle == .glass && button.tintProminence == .primary)
        #expect(button.bezelColor == .controlAccentColor)
    }

    @Test func longTargetsStayInspectableOutsideTheActionButtons() throws {
        let path = "/Volumes/Builds/Projects/Corta/Release/Ship/Local"
        let host = WorkspacePaneStart.manualRemote(fallbackDirectory: path)
        let controller = open(record(.split(vertical: true, position: 0.5,
                                            first: pane(host, focus: true), second: pane(preset))))
        defer { close(controller) }
        let split = try #require(controller.selectedTab?.split)
        let pane = try #require(split.focusedPane)
        let card = try #require(pane.workspaceRecovery.card)
        let primary = try #require(card.primary)
        let document = try #require(primary.superview)
        card.layoutSubtreeIfNeeded()
        let actions = document.subviews.compactMap { $0 as? NSButton }
        let local = try #require(actions.first { $0.accessibilityIdentifier() == "workspace.local" })
        let details = try #require(actions.first { $0.accessibilityIdentifier() == "workspace.details" })
        let labels = document.subviews.compactMap { $0 as? NSTextField }
        let expanded = try #require(labels.first { $0.isSelectable && $0.stringValue == path })
        #expect(expanded.isHidden)
        checkPrimaryGlass(primary)
        #expect(local.bezelStyle == .glass && local.bezelColor == nil)
        let presetPane = try #require(split.panesInLayoutOrder.last)
        let presetCard = try #require(presetPane.workspaceRecovery.card)
        checkPrimaryGlass(try #require(presetCard.primary))
        let layers = presetPane.view.subviews
        let dimIndex = try #require(layers.firstIndex { $0 === presetPane.focus.dimView })
        let cardIndex = try #require(layers.firstIndex(of: presetCard))
        #expect(dimIndex < cardIndex)
        #expect(primary.frame.maxX < local.frame.minX && primary.frame.midY == local.frame.midY)
        #expect(local.title == L10n.text("workspace.local"))
        #expect(local.accessibilityLabel()?.contains(path) == true)
        #expect(details.title.hasSuffix("Ship/Local") && !details.title.contains("Volumes"))
        #expect(details.toolTip == path && card.accessibilityLabel()?.contains(path) == true)
        #expect(!labels.contains { !$0.isHidden && $0.stringValue == pane.workspaceLocation })
        let header = pane.paneHeader.subviews.compactMap { $0 as? NSTextField }
        #expect(header.contains { $0.stringValue == pane.workspaceLocation })
        split.takeFocus(presetPane)
        details.performClick(nil)
        #expect(split.focusedPane === pane && controller.window?.firstResponder === details)
        #expect(!expanded.isHidden && expanded.frame.maxY <= primary.frame.minY)
        details.performClick(nil)
        #expect(expanded.isHidden && pane.session == nil)
        split.swapPaneRight(nil)
        #expect(header.contains { $0.stringValue == pane.workspaceLocation })
    }

    @Test func unavailableDirectoryKeepsEveryChoiceReachableInAShortSplit() throws {
        let controller = open(record(pane(remote, focus: true)))
        defer { close(controller) }
        let window = try #require(controller.window)
        let pane = try #require(controller.selectedTab?.split.focusedPane)
        let path = "/Volumes/External/Projects/Corta/Ship/Offline"
        pane.workspaceRecovery.failed(path: path, error: .spawnFailed(code: ENOENT))
        let card = try #require(pane.workspaceRecovery.card)
        let document = try #require(card.primary?.superview)
        card.frame.size = NSSize(width: 178, height: 150)
        card.layoutSubtreeIfNeeded()
        let labels = document.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
        #expect(labels.contains { $0.stringValue == pane.workspaceLocation })
        #expect(!labels.contains { $0.stringValue.contains(path) })
        let actions = document.subviews.compactMap { $0 as? NSButton }
        #expect(actions.count == 5)
        #expect(actions.contains { $0.accessibilityIdentifier() == "workspace.connect" })
        let retry = try #require(card.primary)
        checkPrimaryGlass(retry)
        #expect(actions.filter { $0 !== retry }.allSatisfy { $0.bezelColor == nil })
        for action in actions {
            #expect(action.frame.minX >= 0 && action.frame.maxX <= document.bounds.width)
            #expect(!actions.contains { $0 !== action && $0.frame.intersects(action.frame) })
            #expect(window.makeFirstResponder(action))
            #expect(action.visibleRect.contains(action.bounds))
        }
        #expect(pane.session == nil && pane.pendingWorkspaceStart == remote)
    }

    @Test func anObsoleteCardButtonCannotTriggerItsReplacement() throws {
        let controller = open(record(pane(remote, focus: true)))
        defer { close(controller) }
        let pane = try #require(controller.selectedTab?.split.focusedPane)
        let card = try #require(pane.workspaceRecovery.card)
        let old = try #require(card.primary)
        let action = try #require(old.action)
        let request = pane.workspaceRecovery.target()
        pane.workspaceRecovery.show(starting: true)
        let cancel = try #require(card.primary)
        try #require(cancel.accessibilityIdentifier() == "workspace.cancelStart")
        #expect(cancel.bezelStyle == .glass && cancel.bezelColor == nil)
        NSApp.sendAction(action, to: card, from: old)
        #expect(request.accepts(pane))
        #expect(card.primary === cancel)
        #expect(controller.window?.firstResponder === cancel)
        cancel.performClick(nil)
        #expect(!request.accepts(pane))
        #expect(card.primary?.accessibilityIdentifier() == "workspace.connect")
    }

    @Test(.enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement),
          .returnKeySerialized, arguments: [UInt16(36), UInt16(76)])
    func holdingTheConfirmationKeyCannotSendInputToANewShell(_ code: UInt16) async throws {
        let controller = open(record(pane(remote, focus: true)))
        defer { close(controller) }
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        let pane = try #require(controller.selectedTab?.split.focusedPane)
        let release = try key(code, in: window, type: .keyUp)
        defer { NSApp.sendEvent(release) }
        window.sendEvent(try key(48, in: window))
        let button = try #require(window.firstResponder as? NSButton)
        try #require(button.accessibilityIdentifier() == "workspace.local")
        window.sendEvent(try key(code, in: window))
        await waitUntil("the requested shell received focus") {
            pane.terminalView != nil && window.firstResponder === pane.terminalView
        }
        let terminal = try #require(pane.terminalView)
        // NSApp routes synthetic key events to the current key window.
        window.makeKeyAndOrderFront(nil)
        var bytes: [UInt8] = []
        terminal.onKeyBytes = { bytes += $0 }
        for _ in 0..<3 { NSApp.sendEvent(try key(code, in: window, repeated: true)) }
        NSApp.sendEvent(release)
        #expect(bytes.isEmpty)
        NSApp.sendEvent(try key(code, in: window))
        #expect(bytes == [13])
    }
}
