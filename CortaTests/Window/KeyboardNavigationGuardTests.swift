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
@Suite(.serialized)
struct KeyboardNavigationGuardTests {
    private static func keyEvent(
        _ type: NSEvent.EventType = .keyDown, keyCode: UInt16, text: String = "\r", isRepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: isRepeat, keyCode: keyCode))
    }

    @Test func simulatorCaptureLeavesCompositionAndPanelKeysLocal() throws {
        let routing = SimulatorKeyboardRouting()
        let terminal = TerminalViewIMETests.makeView()
        for code: UInt16 in [36, 53, 125] {
            let press = try Self.keyEvent(keyCode: code)
            let repeated = try Self.keyEvent(keyCode: code, isRepeat: true)
            let release = try Self.keyEvent(.keyUp, keyCode: code)
            terminal.setMarkedText(
                "zhong", selectedRange: NSRange(location: 5, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(terminal.hasMarkedText())
            #expect(!routing.shouldCapture(press, responder: terminal, panelOpen: false))
            terminal.unmarkText()
            #expect(!routing.shouldCapture(repeated, responder: terminal, panelOpen: false))
            #expect(!routing.shouldCapture(release, responder: terminal, panelOpen: false))
            #expect(routing.shouldCapture(press, responder: terminal, panelOpen: false))
            #expect(routing.shouldCapture(release, responder: terminal, panelOpen: false))
            #expect(!routing.shouldCapture(press, responder: terminal, panelOpen: true))
            #expect(!routing.shouldCapture(release, responder: terminal, panelOpen: false))
            #expect(!routing.shouldCapture(press, responder: NSTextField(), panelOpen: false))
            #expect(routing.shouldCapture(press, responder: terminal, panelOpen: false))
        }
    }

    @Test func tabRenameLeavesEscapeToMarkedText() throws {
        let strip = TabStripView(frame: NSRect(x: 0, y: 0, width: 600, height: TabStripView.height))
        let tab = TabItemView(strip: strip)
        let field = NSTextField()
        let editor = NSTextView(frame: .zero)
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        let cancel = #selector(NSResponder.cancelOperation(_:))
        #expect(!tab.control(field, textView: editor, doCommandBy: cancel))
        editor.unmarkText()
        #expect(tab.control(field, textView: editor, doCommandBy: cancel))
    }

    @Test("WorkspaceKeys swallows repeat Return and Keypad Enter, matching keyUp, and recovers after missed keyUp")
    func workspaceKeysRepeatAndFocusLossRecovery() throws {
        defer { WorkspaceKeys.resetHeldKeys() }
        for code: UInt16 in [36, 76] {
            let press = try Self.keyEvent(keyCode: code)
            let repeatPress = try Self.keyEvent(keyCode: code, isRepeat: true)
            let keyUp = try Self.keyEvent(.keyUp, keyCode: code)
            let otherKey = try Self.keyEvent(keyCode: 0, text: "a")

            WorkspaceKeys.consumeUntilRelease(press)
            #expect(WorkspaceKeys.filter(otherKey) === otherKey)
            #expect(WorkspaceKeys.filter(repeatPress) == nil)
            #expect(WorkspaceKeys.filter(keyUp) == nil)
            // After release, the next independent press passes straight through.
            #expect(WorkspaceKeys.filter(press) === press)

            // Missed keyUp (e.g. app switch / blur): fresh non-repeat keyDown clears guard and passes through.
            WorkspaceKeys.consumeUntilRelease(press)
            #expect(WorkspaceKeys.filter(repeatPress) == nil)
            #expect(WorkspaceKeys.filter(press) === press)
            // Guard is now cleared, so subsequent events are unaffected.
            #expect(WorkspaceKeys.filter(keyUp) === keyUp)
        }
    }

    @Test("QuickJumpPanel yields Return, Escape, and arrows while IME composition is active")
    func quickJumpPanelDefersToIME() throws {
        defer { WorkspaceKeys.resetHeldKeys() }
        let model = QuickJump(entries: [
            .init(title: "API", detail: "live", symbol: "terminal",
                  action: .focus(pane: UUID(), session: UUID())),
        ])
        model.query = "API"
        let panel = QuickJumpPanel(model: model)
        defer { panel.close() }
        var attempts = 0
        panel.activateItem = { _ in attempts += 1; return true }

        let composingView = NSTextView(frame: panel.contentLayoutRect)
        let hostView = NSView(frame: panel.contentLayoutRect)
        hostView.addSubview(composingView)
        panel.contentViewController = nil
        panel.contentView = hostView
        composingView.setMarkedText(
            "zhong", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        panel.makeFirstResponder(composingView)
        #expect(WorkspaceKeys.isComposing(panel.firstResponder))

        for (code, text): (UInt16, String) in [(36, "\r"), (76, "\r"), (53, "\u{1b}"), (125, ""), (126, "")] {
            let event = try Self.keyEvent(keyCode: code, text: text)
            #expect(!panel.handle(event, requireVisible: false))
            #expect(!panel.performKeyEquivalent(with: event))
        }
        #expect(attempts == 0 && model.query == "API" && !panel.didRequestClose)
    }

    @Test("SettingsSearchField defers to IME and clears query on Escape before closing")
    func settingsSearchFieldCoordinatorGuards() throws {
        defer { WorkspaceKeys.resetHeldKeys() }
        var edited: String?
        var submitted = 0
        var moved = 0
        let field = SettingsSearchField(
            field: NSTextField(), text: "font",
            edit: { edited = $0 },
            move: { moved += $0 },
            submit: { submitted += 1 })
        let coordinator = field.makeCoordinator()
        let control = NSTextField()
        let editor = NSTextView()

        // Active IME composition wins for arrows, Return, and Escape.
        editor.setMarkedText(
            "ziti", selectedRange: NSRange(location: 4, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        let down = #selector(NSResponder.moveDown(_:))
        let newline = #selector(NSResponder.insertNewline(_:))
        let cancel = #selector(NSResponder.cancelOperation(_:))
        #expect(!coordinator.control(control, textView: editor, doCommandBy: down))
        #expect(!coordinator.control(control, textView: editor, doCommandBy: newline))
        #expect(!coordinator.control(control, textView: editor, doCommandBy: cancel))
        #expect(edited == nil && submitted == 0 && moved == 0)

        // After commit, arrows, Return, and Escape behave at their expected layers.
        editor.unmarkText()
        #expect(coordinator.control(control, textView: editor, doCommandBy: down))
        #expect(moved == 1)
        #expect(coordinator.control(control, textView: editor, doCommandBy: newline))
        #expect(submitted == 1)
        #expect(coordinator.control(control, textView: editor, doCommandBy: cancel))
        #expect(edited == "")
    }

    @Test("RemoteConnectPanel defers to IME and swallows repeated Return and Keypad Enter")
    func remoteConnectPanelGuards() throws {
        let panel = RemoteConnectPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }

        let editor = NSTextView(frame: panel.contentLayoutRect)
        panel.contentView?.addSubview(editor)
        editor.setMarkedText(
            "ssh", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        panel.makeFirstResponder(editor)
        #expect(WorkspaceKeys.isComposing(panel.firstResponder))
        for (code, text): (UInt16, String) in [(36, "\r"), (76, "\r"), (53, "\u{1b}")] {
            let event = try Self.keyEvent(keyCode: code, text: text)
            #expect(!panel.performKeyEquivalent(with: event))
        }

        editor.unmarkText()
        for code: UInt16 in [36, 76] {
            let repeatReturn = try Self.keyEvent(keyCode: code, isRepeat: true)
            #expect(panel.performKeyEquivalent(with: repeatReturn))
        }
    }
}
