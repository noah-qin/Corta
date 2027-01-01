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

    @Test func keyboardStrokeReleasesOnlyHeldModifiersWhenTheNextPressIsCancelled() {
        var edges = [Int]()
        #expect(throws: CancellationError.self) {
            try SimulatorHIDBridge.sendKeyboardStroke([0xe0, 0xe1, 43]) { usage, down in
                if usage == 43 { throw CancellationError() }
                edges.append(down ? Int(usage) : -Int(usage))
            }
        }
        #expect(edges == [0xe0, 0xe1, -0xe1, -0xe0])
    }

    @Test func keyboardStrokeRetriesOnlyTheFailedReleaseAndNeverRepeatsTab() {
        var edges = [Int]()
        #expect(throws: CortaIPCError.self) {
            try SimulatorHIDBridge.sendKeyboardStroke([0xe1, 43]) { usage, down in
                edges.append(down ? Int(usage) : -Int(usage))
                if !down && edges.count == 3 { throw CortaIPCError(code: "HID_UNAVAILABLE", message: "Lost release") }
            }
        }
        #expect(edges == [0xe1, 43, -43, -43, -0xe1])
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

extension SimulatorKeyboardInputTests {
    @Test func androidKeepsEscapeSeparateFromTheBackButtonAndUsesOneFallbackPerStroke() {
        typealias Manager = AndroidEmulatorManager
        for code: UInt16 in [36, 76] {
            #expect(Manager.capturedKey(keyCode: code, characters: nil, modifiers: []) ==
                    .stroke(nil, adb: ["keyevent", "66"]))
            #expect(Manager.capturedKey(keyCode: code, characters: nil, modifiers: .shift) ==
                    .chord([.key("Shift", .down), .key("Enter", .press), .key("Shift", .up)]))
        }
        #expect(Manager.capturedKey(keyCode: 53, characters: "\u{1b}", modifiers: []) ==
                .stroke(nil, adb: ["keyevent", "111"]))
        #expect(Manager.capturedKey(keyCode: 51, characters: nil, modifiers: []) ==
                .stroke(.key("Backspace", .press), adb: ["keyevent", "67"]))
        #expect(Manager.capturedKey(keyCode: 117, characters: nil, modifiers: .function) ==
                .stroke(.key("Delete", .press), adb: ["keyevent", "112"]))
        #expect(Manager.capturedKey(keyCode: 18, characters: "1", modifiers: []) ==
                .stroke(.text("1"), adb: ["text", "'1'"]))
        #expect(Manager.capturedKey(keyCode: 49, characters: " ", modifiers: []) ==
                .stroke(.text(" "), adb: ["text", "'%s'"]))
        #expect(Manager.capturedKey(keyCode: 48, characters: "\t", modifiers: .shift) ==
                .chord([.key("Shift", .down), .key("Tab", .press), .key("Shift", .up)]))
    }

    @Test func androidHoldsOnlyUnmodifiedReturnWhenKeyeventSupportsDuration() {
        typealias Manager = AndroidEmulatorManager
        #expect(Manager.supportsKeyDuration("  keyevent [--longpress|--duration <duration in ms>] <key> ..."))
        #expect(!Manager.supportsKeyDuration("  keyevent [--longpress] <key> ...\n  swipe --duration <ms>"))
        #expect(!Manager.supportsKeyDuration(""))
        for code: UInt16 in [36, 76] {
            let key = Manager.capturedKey(keyCode: code, characters: nil, modifiers: [], holdEnter: true)
            #expect(key == .stroke(nil, adb: ["keyevent", "--duration", "40", "66"]))
            let shifted = Manager.capturedKey(keyCode: code, characters: nil, modifiers: .shift, holdEnter: true)
            #expect(shifted?.adb == ["keycombination", "59", "66"])
        }
        let backspace = Manager.capturedKey(keyCode: 51, characters: nil, modifiers: [], holdEnter: true)
        #expect(backspace == .stroke(.key("Backspace", .press), adb: ["keyevent", "67"]))
    }

    @Test func androidWithNoControlServiceKeepsModifiersAndChecksBeforeTheWholeChord() async throws {
        typealias Manager = AndroidEmulatorManager
        let select = try #require(Manager.capturedKey(keyCode: 123, characters: nil, modifiers: .shift))
        #expect(select.adb == ["keycombination", "59", "21"])
        let all = try #require(Manager.capturedKey(keyCode: 0, characters: nil, modifiers: .control, unmodified: "a"))
        #expect(all.adb == ["keycombination", "113", "29"])
        let both = Manager.capturedKey(keyCode: 48, characters: nil, modifiers: [.shift, .control])
        #expect(both?.adb == ["keycombination", "113", "59", "61"])
        let unsupported = try #require(Manager.capturedKey(keyCode: 44, characters: nil, modifiers: .control,
                                                         unmodified: "/"))
        #expect(unsupported.adb == nil)
        let serial = "no-endpoint-" + UUID().uuidString
        var checks = 0
        await #expect(throws: CancellationError.self) {
            try await select.send(serial: serial) {
                checks += 1
                if checks == 2 { throw CancellationError() }
            }
        }
        #expect(checks == 2)
        await #expect(throws: CortaIPCError.self) {
            try await unsupported.send(serial: serial) {}
        }
    }

    @Test func androidWithNoControlServiceRechecksCaptureBeforeUsingADB() async throws {
        let serial = "no-endpoint-" + UUID().uuidString
        let key = try #require(AndroidEmulatorManager.capturedKey(keyCode: 51, characters: nil, modifiers: []))
        var checks = 0
        await #expect(throws: CancellationError.self) {
            try await key.send(serial: serial) {
                checks += 1
                if checks == 2 { throw CancellationError() }
            }
        }
        #expect(checks == 2)
    }

    @Test func queuedKeyboardWorkIsOrderedAndCancelledWithItsEditor() async throws {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 480),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let sidebar = SimulatorSidebarViewController()
        sidebar.model.device = CortaIPCDevice(udid: UUID().uuidString, name: "Test", runtime: "iOS", state: "Booted")
        panel.contentViewController = sidebar
        sidebar.setKeyboardCapture(true)
        defer { sidebar.setKeyboardCapture(false) }
        let target = try #require(sidebar.model.actionTarget)
        var events = [String]()
        sidebar.enqueueKeystroke(target: target) {
            events.append("start")
            await Task.yield()
            events.append("end")
        }
        sidebar.enqueueKeystroke(target: target) { events.append("next") }
        await sidebar.keyboardDelivery?.value
        #expect(events == ["start", "end", "next"])

        sidebar.enqueueKeystroke(target: target) {
            events.append("active")
            do {
                try await Task.sleep(for: .seconds(2))
                events.append("stale")
            } catch is CancellationError {
                events.append("cancelled")
            } catch { Issue.record(error) }
        }
        sidebar.enqueueKeystroke(target: target) { events.append("queued") }
        let worker = try #require(sidebar.keyboardDelivery)
        let deadline = ContinuousClock.now + .seconds(1)
        while events.last != "active", ContinuousClock.now < deadline { await Task.yield() }
        try #require(events.last == "active")
        sidebar.setKeyboardCapture(false)
        await worker.value
        #expect(events == ["start", "end", "next", "active", "cancelled"])
        #expect(!panel.isVisible)
    }

    @Test func failedEditDiscardsQueuedSubmitButKeepsReleaseAndNextInput() async throws {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 480),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let sidebar = SimulatorSidebarViewController()
        sidebar.model.device = CortaIPCDevice(udid: UUID().uuidString, name: "Test", runtime: "iOS", state: "Booted")
        panel.contentViewController = sidebar
        sidebar.setKeyboardCapture(true)
        defer { sidebar.setKeyboardCapture(false) }
        let target = try #require(sidebar.model.actionTarget)
        let editor = try #require(sidebar.keyboardInput)
        var events = [String]()
        editor.insertText(String(repeating: "x", count: 4097),
                          replacementRange: NSRange(location: NSNotFound, length: 0))
        sidebar.enqueueKeystroke(target: target) { events.append("submit") }
        sidebar.enqueueKeystroke(target: target, isRelease: true) { events.append("release") }
        await sidebar.keyboardDelivery?.value
        #expect(sidebar.model.hidError == "Expected 1 to 4096 bytes of text.")
        #expect(events == ["release"])
        #expect(sidebar.keyboardInput === editor)
        #expect(editor.keystrokes.isEmpty)
        sidebar.enqueueKeystroke(target: target) { events.append("new input") }
        await sidebar.keyboardDelivery?.value
        #expect(events == ["release", "new input"])
        #expect(!panel.isVisible)
    }

    @Test func switchingDevicesDropsQueuedKeystrokesEvenIfTheOriginalDeviceReturns() async throws {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 480),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let sidebar = SimulatorSidebarViewController()
        let original = CortaIPCDevice(udid: UUID().uuidString, name: "One", runtime: "iOS", state: "Booted")
        sidebar.model.device = original
        panel.contentViewController = sidebar
        sidebar.setKeyboardCapture(true)
        defer { sidebar.setKeyboardCapture(false) }
        let target = try #require(sidebar.model.actionTarget)
        let editor = try #require(sidebar.keyboardInput)
        var delivered = 0
        sidebar.enqueueKeystroke(target: target) { delivered += 1 }
        sidebar.model.device = CortaIPCDevice(udid: UUID().uuidString, name: "Two", runtime: "iOS", state: "Booted")
        sidebar.model.device = original
        await sidebar.keyboardDelivery?.value
        #expect(delivered == 0)
        #expect(editor.keystrokes.isEmpty)
        #expect(!sidebar.model.isCapturingKeyboard)
        #expect(!panel.isVisible)
    }
}

extension SimulatorKeyboardInputTests {
    @Test func textRetryClearsOnlyItsOwnFailure() throws {
        let model = SimulatorSidebarModel()
        model.device = CortaIPCDevice(udid: UUID().uuidString, name: "One", runtime: "iOS", state: "Booted")
        let target = try #require(model.actionTarget)
        let failure = "Failed to send Android input."
        model.beginTextInput(for: target)(failure)
        #expect(model.hidError == failure)
        model.beginTextInput(for: target)(nil)
        #expect(model.hidError == nil)
        model.beginTextInput(for: target)(failure)
        let retry = model.beginTextInput(for: target)
        model.hidError = failure
        retry(nil)
        #expect(model.hidError == failure)
        let pending = model.beginTextInput(for: target)
        model.showIssue(SimulatorIssue("Another action"))
        pending("Late failure")
        #expect(model.actionIssue?.summary == "Another action")
    }

    @Test func obsoleteTextCompletionsCannotChangeTheCurrentNotice() throws {
        let model = SimulatorSidebarModel()
        model.device = CortaIPCDevice(udid: UUID().uuidString, name: "One", runtime: "iOS", state: "Booted")
        let target = try #require(model.actionTarget)
        let success = model.beginTextInput(for: target)
        let failure = model.beginTextInput(for: target)
        model.beginTextInput(for: target)("Latest")
        success(nil)
        #expect(model.hidError == "Latest")
        failure("Late failure")
        #expect(model.hidError == "Latest")
        let old = model.beginTextInput(for: target)
        let device = model.device
        model.device = nil
        model.device = device
        #expect(model.actionTarget != target)
        #expect(model.hidError == nil)
        old("Previous target")
        #expect(model.hidError == nil)
        model.hidError = "Unrelated"
        model.invalidateActions()
        #expect(model.hidError == "Unrelated")
    }
}
