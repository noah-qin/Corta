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
@Suite(.serialized)
struct SimulatorKeyboardInputTests {
    @Test func offscreenCaptureOwnsAndRestoresTheWindowResponder() throws {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 480),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let local = NSTextView(frame: NSRect(x: 0, y: 0, width: 110, height: 30))
        let content = try #require(window.contentView)
        content.addSubview(local)
        try #require(window.makeFirstResponder(local))
        let editor = SimulatorKeyboardInput.make()
        editor.previousResponder = window.firstResponder
        content.addSubview(editor)
        try #require(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)
        editor.detach()
        #expect(window.firstResponder === local)
        #expect(!window.isVisible)
        #expect(local.string.isEmpty)
    }

    @Test func commitsMarkedTextExactlyOnceWithoutSendingCandidates() {
        let editor = SimulatorKeyboardInput.make()
        var received = [String]()
        editor.onCommit = { received.append($0) }
        let range = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: range)
        #expect(editor.hasMarkedText())
        #expect(received.isEmpty)
        editor.insertText(NSAttributedString(string: "中"), replacementRange: range)
        editor.insertText("abc123", replacementRange: range)
        #expect(received == ["中", "abc123"])
        #expect(!editor.hasMarkedText())
        #expect(editor.string.isEmpty)
        editor.detach()
        editor.insertText("late", replacementRange: range)
        #expect(received.count == 2)
    }

    @Test func captureOnlyClaimsItsOwnEditorAndLeavesHardwareKeysAlone() throws {
        let editor = SimulatorKeyboardInput.make()
        let routing = SimulatorKeyboardRouting()
        func press(_ text: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0))
        }
        let letter = try press("a")
        #expect(SimulatorKeyboardInput.isText(letter))
        #expect(try !SimulatorKeyboardInput.isText(press("\r")))
        #expect(try !SimulatorKeyboardInput.isText(press("\u{7f}")))
        #expect(try !SimulatorKeyboardInput.isText(press("\u{f700}")))
        #expect(try !SimulatorKeyboardInput.isText(press("q", flags: [.command])))
        #expect(!routing.shouldCapture(letter, responder: NSTextView(), panelOpen: false))
        #expect(routing.shouldCapture(letter, responder: editor, panelOpen: false))
        #expect(!routing.shouldCapture(letter, responder: editor, panelOpen: true))
    }

    @Test func viewportCannotExpandAWindowOrStayScrolledPastASmallerDocument() {
        let viewport = SimulatorViewport(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        let document = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 800))
        viewport.documentView = document
        let clip = viewport.contentView
        clip.scroll(to: CGPoint(x: 0, y: 320))
        #expect(clip.bounds.minY > 0)
        document.setFrameSize(clip.bounds.size)
        #expect(clip.constrainBoundsRect(clip.bounds).origin == .zero)
    }
}
