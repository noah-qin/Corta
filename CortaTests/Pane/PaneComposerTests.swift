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
import Foundation
import Testing

@testable import Corta
@testable import CortaTerminal

extension CommandsTestHost: PaneComposerHost {}

/// The compose field (#540): what it sends goes down the paste path and
/// nowhere else, its keys are ⌘Return and Esc and nothing an input method is
/// composing with, and a draft not sent stays with the pane.
///
/// The children are real: a shell that turns bracketed paste on and writes
/// what it reads, byte for byte, to a scratch file, or `cat` without it. The
/// input method itself is human-only (the launched-app check); here its
/// marked text is set the way one sets it, through `setMarkedText`.
@MainActor
@Suite(.serialized)
struct PaneComposerTests {
    @MainActor
    struct Fixture {
        let host: CommandsTestHost
        let composer: PaneComposer
        let window: NSWindow
        let session: TerminalSession

        func tearDown() {
            host.commands.pasteWarningAnswer = nil
            host.commands.cancelPasteScan()
            composer.detach()
            session.stop()
            window.close()
        }
    }

    /// A pane in a window, its composer, and a running child.
    func makeFixture(
        executable: String = "/bin/cat", arguments: [String] = [], seams: TerminalSession.Seams = .init()
    ) throws -> Fixture {
        let host = CommandsTestHost()
        let session = try TerminalSession(
            executable: executable, arguments: arguments, environment: ChildEnvironment.default(),
            size: TerminalSize(rows: 10, columns: 60), workingDirectory: "/", seams: seams)
        session.start()
        host.session = session
        host.isOperable = true
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host.view
        return Fixture(host: host, composer: PaneComposer(host: host), window: window, session: session)
    }

    private func wait(_ what: Comment, until condition: () -> Bool) throws {
        let deadline = SuspendingClock.now + .seconds(5 * Double(testTimeoutScale))
        while SuspendingClock.now < deadline, !condition() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        #expect(condition(), what)
    }

    private func key(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode))
    }

    @Test("⌘Return and keypad ⌘Enter send; Return, ⇧⌘Return and ⌥⌘Return do not")
    func sendKeyIsCommandReturnOnly() throws {
        #expect(ComposerTextView.isSendKey(try key(36, "\r", .command)))
        #expect(ComposerTextView.isSendKey(try key(76, "\u{3}", .command)))
        #expect(!ComposerTextView.isSendKey(try key(36, "\r")))
        #expect(!ComposerTextView.isSendKey(try key(36, "\r", [.command, .shift])))
        #expect(!ComposerTextView.isSendKey(try key(36, "\r", [.command, .option])))
        #expect(ComposerTextView.isCloseKey(try key(53, "\u{1B}")))
        #expect(!ComposerTextView.isCloseKey(try key(53, "\u{1B}", .command)))
    }

    /// The child turns `?2004` on and writes what it reads, raw, to a file:
    /// the text arrives once, between the paste markers, its control
    /// character stripped, and with no Return after it — submitting is the
    /// user's, in the program. A newline still asks first; this test answers
    /// yes, which is what keeps the sheet from waiting on a click.
    @Test("a send arrives as one bracketed paste, sanitised, with nothing appended")
    func sendIsABracketedPaste() throws {
        let capture = FileManager.default.temporaryDirectory
            .appendingPathComponent("corta-composer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: capture) }
        let script =
            "printf '\\033[?2004h'; stty raw -echo; printf 'READY\\n'; exec cat > '\(capture.path)'"
        let fixture = try makeFixture(executable: "/bin/sh", arguments: ["-c", script])
        defer { fixture.tearDown() }
        try wait("the child is ready, bracketed paste on") {
            fixture.session.isBracketedPasteEnabled
                && fixture.session.snapshot().logicalLines().contains { $0.text.contains("READY") }
        }

        fixture.host.commands.pasteWarningAnswer = { _ in true }
        fixture.composer.show()
        let textView = try #require(fixture.composer.textView)
        #expect(fixture.composer.isOpen)
        #expect(fixture.window.firstResponder === textView, "the field takes the keyboard")
        textView.string = "第一行\n第二行\u{07} done"
        #expect(textView.handlesKey(try key(36, "\r", .command)))

        #expect(!fixture.composer.isOpen, "sending closes the field")
        #expect(fixture.composer.draft.isEmpty, "a sent text is no draft")
        let expected = Array("\u{1B}[200~第一行\n第二行 done\u{1B}[201~".utf8)
        try wait("the child read the paste") {
            (try? Data(contentsOf: capture)).map(Array.init) == expected
        }
        // Nothing follows it: no Return was appended.
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        #expect((try? Data(contentsOf: capture)).map(Array.init) == expected)
    }

    /// Without `?2004` a multi-line text raises the paste warning, as ⌘V's
    /// would; answered Cancel, nothing is sent and the text comes back as
    /// the draft.
    @Test("an unbracketed multi-line send asks first, and a refusal keeps the draft")
    func unbracketedMultilineWarns() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        var asked: [Paste.PasteRisk] = []
        fixture.host.commands.pasteWarningAnswer = { risks in
            asked = risks
            return false
        }
        fixture.composer.show()
        let textView = try #require(fixture.composer.textView)
        textView.string = "one\ntwo"
        fixture.composer.send()

        #expect(asked.contains(.multiline))
        #expect(!fixture.composer.isOpen)
        #expect(fixture.composer.draft == "one\ntwo", "a send that did not happen gives the text back")
        fixture.composer.show()
        #expect(fixture.composer.textView?.string == "one\ntwo")
        #expect(fixture.composer.model.isEmpty == false)
    }

    @Test("an offer opens the composer and appends to both saved and live drafts")
    func offersAppendToDraft() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.composer.show()
        try #require(fixture.composer.textView).string = "saved"
        fixture.composer.close()
        #expect(fixture.composer.offer("first"))
        let field = try #require(fixture.composer.textView)
        #expect(field.string == "saved\n\nfirst")
        field.insertText(" edited", replacementRange: NSRange(location: field.string.utf16.count, length: 0))
        #expect(fixture.composer.offer("second"))
        #expect(fixture.composer.textView === field)
        #expect(field.string == "saved\n\nfirst edited\n\nsecond")
        #expect(fixture.window.firstResponder === field)
        #expect(!fixture.composer.model.isEmpty)
        #expect(!fixture.session.snapshot().logicalLines().contains { $0.text.contains("second") })
    }

    /// The warning takes time to answer; the pane may get a new session
    /// meanwhile. The text was meant for the old one, so it goes nowhere.
    @Test("a pane rebuilt with a new session while the warning is up discards the send")
    func newSessionDiscardsThePendingSend() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        let replacement = try TerminalSession(
            executable: "/bin/cat", arguments: [], environment: ChildEnvironment.default(),
            size: TerminalSize(rows: 10, columns: 60), workingDirectory: "/")
        replacement.start()
        defer { replacement.stop() }
        fixture.host.commands.pasteWarningAnswer = { _ in
            fixture.host.session = replacement
            return true
        }
        fixture.composer.show()
        try #require(fixture.composer.textView).string = "MARK1\nMARK2"
        fixture.composer.send()

        #expect(fixture.composer.draft == "MARK1\nMARK2")
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        for session in [fixture.session, replacement] {
            #expect(!session.snapshot().logicalLines().contains { $0.text.contains("MARK") })
        }
    }

    /// While an input method composes, Esc is the composition's to cancel and
    /// ⌘Return is not a send; with nothing marked, Esc closes the field and
    /// keeps what was written.
    @Test("marked text keeps Esc and ⌘Return; without it Esc closes and keeps the draft")
    func compositionOwnsItsKeys() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.composer.show()
        let textView = try #require(fixture.composer.textView)
        textView.string = "你好"
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        textView.setMarkedText(
            "shi", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText())

        #expect(!textView.handlesKey(try key(53, "\u{1B}")), "Esc goes to the input method")
        #expect(!textView.handlesKey(try key(36, "\r", .command)), "⌘Return does not send a preedit")
        textView.cancelOperation(nil)
        #expect(fixture.composer.isOpen)

        textView.unmarkText()
        textView.string = "你好"
        #expect(textView.handlesKey(try key(53, "\u{1B}")))
        #expect(!fixture.composer.isOpen)
        #expect(fixture.composer.draft == "你好")
        #expect(!fixture.session.snapshot().logicalLines().contains { $0.text.contains("你好") })
    }

    @Test("Return is the text view's own: a newline, never a send")
    func returnIsANewline() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.composer.show()
        let textView = try #require(fixture.composer.textView)
        #expect(!textView.handlesKey(try key(36, "\r")))
        textView.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
        textView.insertNewline(nil)
        textView.insertText("b", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.string == "a\nb")
        #expect(fixture.composer.isOpen)
    }

    /// Closing without sending drops an unfinished composition: the preedit
    /// is not text the user chose.
    @Test("closing mid-composition keeps the committed text only")
    func closeDropsThePreedit() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        fixture.composer.show()
        let textView = try #require(fixture.composer.textView)
        textView.string = "draft "
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        textView.setMarkedText(
            "zhong", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        fixture.composer.close()
        #expect(fixture.composer.draft == "draft ")
    }

    @Test("a pane without a running session greys the command and opens nothing")
    func failedPaneOffersNothing() throws {
        let host = CommandsTestHost()
        let composer = PaneComposer(host: host)
        let item = NSMenuItem(title: "", action: TerminalCommand.composeText.action, keyEquivalent: "")
        #expect(!composer.validateMenuItem(item))
        composer.show()
        #expect(!composer.isOpen)
    }

    @Test("the pane answers Compose Text and validates it through its composer")
    func paneForwardsTheCommand() {
        let pane = TerminalPaneViewController()
        #expect(pane.responds(to: TerminalCommand.composeText.action))
        let item = NSMenuItem(title: "", action: TerminalCommand.composeText.action, keyEquivalent: "")
        #expect(!pane.validateMenuItem(item), "a pane that never started has nothing to send to")
    }
}

extension PaneComposerTests {
    @Test("a rejected draft reopens with its selection and goes exactly once on manual retry")
    func draftSurvivesBackpressure() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let composer = fixture.composer
        fixture.host.terminalView = TerminalView(frame: .zero)
        let text = "keep my draft"
        let selection = NSRange(location: 5, length: 2)
        try writer.paused(fixture.session, full: true) {
            composer.show()
            let field = try #require(composer.textView)
            field.string = text
            field.setSelectedRange(selection)
            #expect(field.handlesKey(try key(36, "\r", .command)))
            #expect(!fixture.session.hasPendingPaste)
            #expect(composer.draft == text)
            let label = fixture.host.terminalView.toastLayer?.sublayers?.last as? CATextLayer
            let message = (label?.string as? NSAttributedString)?.string
            #expect(message == L10n.format("composer.queueFull", L10n.text("command.composeText")))
            composer.show()
            #expect(composer.textView?.string == text)
            #expect(composer.textView?.selectedRange() == selection)
            #expect(!composer.model.isEmpty)
            #expect(fixture.window.firstResponder === composer.textView)
        }
        #expect(writer.chunks.count == 1)
        composer.send()
        fixture.session.waitForQueuedWrites()
        #expect(writer.chunks.count == 2)
        #expect(writer.chunks.dropFirst().first == Array(text.utf8))
        #expect(composer.draft.isEmpty)
        composer.show()
        #expect(composer.textView?.string == "")
        #expect(!composer.model.canRecover)
    }

    @Test("empty text and a Pinyin preedit stay in the editor, even with the Send button")
    func emptyAndMarkedTextDoNotSend() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        fixture.host.terminalView = TerminalView(frame: .zero)
        let composer = fixture.composer
        composer.show()
        composer.send()
        #expect(composer.isOpen)
        let field = try #require(composer.textView)
        field.insertText("你好", replacementRange: NSRange(location: 0, length: 0))
        field.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.model.onSend()
        #expect(field.hasMarkedText())
        #expect(field.string == "你好shi")
        #expect(composer.textView === field)
        fixture.session.waitForQueuedWrites()
        #expect(writer.chunks.isEmpty)
        #expect(fixture.host.terminalView.toastLayer == nil)
    }

    @Test("an oversized draft reopens intact without any queued prefix")
    func oversizedDraft() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        let composer = fixture.composer
        composer.show()
        let text = String(repeating: "a", count: Paste.maximumBytes + 1)
        try #require(composer.textView).string = text
        composer.send()
        #expect(!fixture.session.hasPendingPaste)
        #expect(composer.draft.utf8.count == text.utf8.count)
        composer.show()
        #expect(composer.textView?.string == text)
        #expect(!composer.model.isEmpty)
    }

    @Test("a cancelled scan cannot replace a newer live or saved draft",
        arguments: [false, true])
    func recoverWhileEditing(closeNew: Bool) async throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let composer = fixture.composer
        let original = "旧稿🙂" + String(repeating: "x", count: Paste.synchronousScanLimit)
        composer.show()
        let field = try #require(composer.textView)
        field.string = original
        field.setSelectedRange(NSRange(location: 2, length: 2))
        composer.send()
        let scan = try #require(fixture.host.commands.pasteScan)
        composer.offer("new")
        if closeNew { composer.close() }
        fixture.host.commands.cancelPasteScan()
        await scan.task.value
        #expect(composer.isOpen != closeNew)
        composer.show()
        let current = try #require(composer.textView)
        #expect(current.string == "new")
        #expect(composer.model.canRecover)
        composer.model.onRecover()
        #expect(current.string == "new\n\n" + original)
        #expect(current.selectedRange() == NSRange(location: 7, length: 2))
        #expect(!composer.model.canRecover)
        #expect(fixture.window.firstResponder === current)
        #expect(writer.chunks.isEmpty)
    }

    @Test("an admitted scan leaves the new draft alone and offers no recovery")
    func acceptedScanKeepsNewDraft() async throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let composer = fixture.composer
        let original = String(repeating: "文", count: Paste.synchronousScanLimit)
        composer.offer(original)
        composer.send()
        let scan = try #require(fixture.host.commands.pasteScan)
        composer.offer("new")
        await scan.task.value
        fixture.session.waitForQueuedWrites()
        #expect(writer.chunks == Paste.chunks(for: original, bracketedPasteEnabled: false))
        #expect(composer.textView?.string == "new")
        #expect(!composer.model.canRecover)
        composer.close()
        #expect(composer.draft == "new")
    }

    @Test("the original unsanitised draft stays accessible after the session stops")
    func stoppedDuringWarning() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        let composer = fixture.composer
        let original = "原稿\u{07}\nline two"
        fixture.host.commands.pasteWarningAnswer = { _ in
            fixture.session.stop()
            return true
        }
        composer.show()
        try #require(composer.textView).string = original
        composer.send()
        let item = NSMenuItem(title: "", action: TerminalCommand.composeText.action, keyEquivalent: "")
        #expect(composer.validateMenuItem(item))
        composer.show()
        #expect(composer.textView?.string == original)
        #expect(!fixture.session.hasPendingPaste)
    }
}

extension PaneComposerTests {
    private final class RejectEdit: NSObject, NSTextViewDelegate {
        func textView(
            _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
        ) -> Bool { false }
    }

    @Test func offerRequiresAnEditableDraftOutsideComposition() throws {
        let fixture = try makeFixture()
        defer { fixture.tearDown() }
        let composer = fixture.composer
        composer.show()
        let field = try #require(composer.textView)
        field.string = "旧稿🙂"
        let selection = NSRange(location: 2, length: 2)
        field.setSelectedRange(selection)
        let reject = RejectEdit()
        field.delegate = reject
        withExtendedLifetime(reject) {
            #expect(!composer.offer("refused"))
        }
        #expect(field.string == "旧稿🙂")
        #expect(field.selectedRange() == selection)
        field.delegate = nil
        field.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        let before = field.string
        let marked = field.markedRange()
        #expect(!composer.offer("during composition"))
        #expect(field.string == before)
        #expect(field.markedRange() == marked)
        #expect(!fixture.session.hasPendingPaste)
    }
}
