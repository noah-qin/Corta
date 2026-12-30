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
import CortaIPC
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

extension SimulatorKeyboardInputTests {
    private func key(
        _ code: UInt16, _ text: String, type: NSEvent.EventType = .keyDown,
        flags: NSEvent.ModifierFlags = [], repeated: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code))
    }

    @Test func physicalEditingKeysUseHardwareActionsOnceOnBothPlatforms() throws {
        struct Stroke {
            let code: UInt16
            let text: String
            let usage: UInt32
            let android: String
            let adb: Int
        }
        let cases = [
            Stroke(code: 36, text: "\r", usage: 40, android: "Enter", adb: 66),
            Stroke(code: 76, text: "\u{3}", usage: 40, android: "Enter", adb: 66),
            Stroke(code: 51, text: "\u{7f}", usage: 42, android: "Backspace", adb: 67),
            Stroke(code: 117, text: "\u{f728}", usage: 76, android: "Delete", adb: 112),
            Stroke(code: 48, text: "\t", usage: 43, android: "Tab", adb: 61),
            Stroke(code: 53, text: "\u{1b}", usage: 41, android: "Escape", adb: 111),
            Stroke(code: 123, text: "\u{f702}", usage: 80, android: "ArrowLeft", adb: 21),
            Stroke(code: 124, text: "\u{f703}", usage: 79, android: "ArrowRight", adb: 22),
            Stroke(code: 125, text: "\u{f701}", usage: 81, android: "ArrowDown", adb: 20),
            Stroke(code: 126, text: "\u{f700}", usage: 82, android: "ArrowUp", adb: 19),
        ]
        let editor = SimulatorKeyboardInput.make()
        var commits = [String]()
        editor.onCommit = { commits.append($0) }
        #expect(cases.count == SimulatorEditingKey.allCases.count)
        for stroke in cases {
            let code = stroke.code
            let text = stroke.text
            let press = try key(code, text)
            let repeated = try key(code, text, repeated: true)
            let release = try key(code, text, type: .keyUp)
            let mapping = try #require(SimulatorEditingKey(rawValue: code))
            #expect(!editor.interpret(press))
            #expect(SimulatorKeyboardInput.keyboardUsage(for: press) == stroke.usage)
            #expect(mapping.android.key == stroke.android)
            #expect(mapping.android.keyCode == stroke.adb)
            #expect(try !SimulatorKeyboardInput.isText(key(code, "")))
            #expect(editor.interpret(repeated) == (code == 36 || code == 76))
            #expect(!editor.interpret(release))
            #expect(SimulatorKeyboardInput.keyboardUsage(for: release) == nil)
        }
        #expect(commits.isEmpty)
        #expect(try SimulatorKeyboardInput.isText(key(14, "", flags: .option)))
    }

    @Test func compositionRetainsEditingKeyRepeatsUntilRelease() throws {
        let editor = SimulatorKeyboardInput.make()
        var commits = [String]()
        editor.onCommit = { commits.append($0) }
        let range = NSRange(location: NSNotFound, length: 0)
        for (code, text): (UInt16, String) in [(51, "\u{7f}"), (36, "\r"), (76, "\u{3}"), (123, "\u{f702}")] {
            editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: range)
            #expect(try editor.interpret(key(code, text)))
            editor.insertText("中", replacementRange: range)
            #expect(try editor.interpret(key(code, text, repeated: true)))
            #expect(try editor.interpret(key(code, text, type: .keyUp)))
            #expect(try !editor.interpret(key(code, text)))
        }
        #expect(commits == ["中", "中", "中", "中"])
    }

    @Test func modifiersOnlyApplyToTheCapturedStroke() throws {
        let chord = try key(9, "V", flags: [.command, .shift])
        #expect(SimulatorKeyboardInput.keyboardUsage(for: chord) == 25)
        #expect(SimulatorHIDBridge.keyboardModifiers(chord.modifierFlags) == [0xe1, 0xe3])
        #expect(SimulatorHIDBridge.keyboardModifiers([.control, .option, .function, .numericPad]) == [0xe0, 0xe2])
        #expect(SimulatorHIDBridge.keyboardModifiers([]).isEmpty)
    }

    @Test func resigningOnlyTheCapturingWindowDiscardsCompositionAndReleasesFocus() throws {
        func makePanel() -> NSPanel {
            NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 480),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        let panel = makePanel()
        let other = makePanel()
        let sidebar = SimulatorSidebarViewController()
        sidebar.model.device = CortaIPCDevice(udid: UUID().uuidString, name: "Test", runtime: "iOS", state: "Booted")
        panel.contentViewController = sidebar
        sidebar.setKeyboardCapture(true)
        defer { sidebar.setKeyboardCapture(false) }
        let editor = try #require(sidebar.keyboardInput)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        #expect(editor.hasMarkedText())
        #expect(sidebar.model.isCapturingKeyboard)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        #expect(!sidebar.model.isCapturingKeyboard)
        #expect(!editor.hasMarkedText())
        #expect(sidebar.keyboardInput == nil)
        #expect(sidebar.keyboardDelivery == nil)
        #expect(sidebar.keyboardEventMonitor == nil)
        #expect(!panel.isVisible && !other.isVisible)
    }
}
