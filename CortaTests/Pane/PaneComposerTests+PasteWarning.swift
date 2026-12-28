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

extension PaneComposerTests {
    private func warningKey(_ code: UInt16, _ text: String, in sheet: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    private func controls(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { controls(in: $0) }
    }

    private final class CancelSpy: NSButton {
        var clicks = 0
        override func performClick(_ sender: Any?) { clicks += 1 }
    }

    @Test func previewLeavesMarkedTextToTheInputMethod() throws {
        let preview = PastePreviewTextView(frame: .zero)
        let cancel = CancelSpy(frame: .zero)
        preview.cancelButton = cancel
        preview.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                              replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(preview.hasMarkedText())
        preview.cancelOperation(nil)
        #expect(cancel.clicks == 0)
        preview.unmarkText()
        preview.cancelOperation(nil)
        #expect(cancel.clicks == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func escapeRejectsOnce(protected: Bool, tab: Bool) async throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let host = fixture.host
        if protected {
            host.protectedDestination = .connected("api", .production)
            try #require(host.commands.dropInputContext != nil)
        }
        fixture.window.orderFront(nil)
        try #require(NSAlert.canPresentSheet(on: fixture.window))
        var rejected = 0
        var sent = 0
        host.commands.insertAsPaste("one\ntwo", validate: nil, onRejection: { reason in
            #expect(reason == .discarded)
            rejected += 1
        }, onSent: { sent += 1 })
        let sheet = try #require(fixture.window.attachedSheet)
        let views = controls(in: try #require(sheet.contentView))
        let buttons = views.compactMap { $0 as? NSButton }
        let cancel = try #require(buttons.first { $0.title == L10n.text("common.cancel") })
        #expect(cancel.keyEquivalent == "\u{1b}")
        let suppress = buttons.first { $0.title == L10n.text("paste.warning.suppress") }
        if protected {
            #expect(suppress == nil)
            let paste = try #require(buttons.first { $0.title == L10n.text("common.paste") })
            #expect(paste.hasDestructiveAction && paste.keyEquivalent.isEmpty)
            #expect(sheet.defaultButtonCell == nil)
        } else {
            let checkbox = try #require(suppress)
            checkbox.state = .on
        }
        if tab { sheet.sendEvent(try warningKey(48, "\t", in: sheet)) }
        let escape = try warningKey(53, "\u{1b}", in: sheet)
        try #require(sheet.performKeyEquivalent(with: escape))
        await waitUntil("Escape dismissed the paste sheet") { fixture.window.attachedSheet == nil && rejected > 0 }
        fixture.session.waitForQueuedWrites()
        #expect(rejected == 1 && sent == 0)
        #expect(!host.commands.suppressPasteWarnings)
        #expect(writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
    }

    @Test(arguments: [false, true])
    func previewEscapeRestoresSelection(textCommand: Bool) async throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        fixture.window.orderFront(nil)
        try #require(NSAlert.canPresentSheet(on: fixture.window))
        let draft = "第一行\nzweite Zeile"
        let selection = NSRange(location: 1, length: 2)
        fixture.composer.show()
        let editor = try #require(fixture.composer.textView)
        editor.string = draft
        editor.setSelectedRange(selection)
        fixture.composer.send()
        let sheet = try #require(fixture.window.attachedSheet)
        let views = controls(in: try #require(sheet.contentView))
        let preview = try #require(views.compactMap { $0 as? PastePreviewTextView }.first)
        try #require(sheet.makeFirstResponder(preview))
        if textCommand {
            preview.cancelOperation(nil)
        } else {
            preview.keyDown(with: try warningKey(53, "\u{1b}", in: sheet))
        }
        await waitUntil("draft restored") { fixture.window.attachedSheet == nil && fixture.composer.draft == draft }
        fixture.composer.show()
        #expect(fixture.composer.textView?.string == draft)
        #expect(fixture.composer.textView?.selectedRange() == selection)
        #expect(!fixture.composer.model.canRecover)
        fixture.session.waitForQueuedWrites()
        #expect(writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
    }
}
