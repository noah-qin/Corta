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
    private final class PreviewHost: NSWindow {
        var preview: NSWindow?
        var finish: ((NSApplication.ModalResponse) -> Void)?

        override func beginSheet(
            _ sheetWindow: NSWindow, completionHandler: ((NSApplication.ModalResponse) -> Void)? = nil
        ) {
            preview = sheetWindow
            finish = completionHandler
        }
    }

    @Test(arguments: [false, true], [false, true])
    func reviewedTextIsTheOnlyDraftAddition(command: Bool, bodyOnly: Bool) throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let host = PreviewHost(contentRect: fixture.window.frame, styleMask: .titled, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let payload = try #require(AgentPanePayload.make(
            text: "日志🙂 /original/path\u{1b}\nexpected 200\ntoken=example", paneName: "Build", host: "build.invalid",
            directory: "/generated", command: command ? "test" : nil, exitStatus: command ? 1 : nil))
        let composer = fixture.composer
        try #require(composer.offer("existing"))
        for cancel in [true, false] {
            AgentPanePreview.present(payload, to: "Local Agent", in: host) { text, name in
                #expect(name == (bodyOnly ? "Terminal" : "Build"))
                #expect(composer.offer(text))
            }
            let sheet = try #require(host.preview)
            let view = try #require(sheet.contentView)
            view.layoutSubtreeIfNeeded()
            try #require(!sheet.isVisible && !host.isVisible)
            let preview = try chooseMode(bodyOnly, in: view)
            let expected = ShareRedaction.mask(bodyOnly ? payload.fencedBody : payload.text)
            #expect(preview == expected && preview.contains("/original/path") && !preview.contains("token=example"))
            #expect(composer.textView?.string == "existing")
            let character = cancel ? "\u{1b}" : "\r"
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: cancel ? 53 : 36))
            if !cancel { try recordHiddenWindow(sheet, named: "agent-\(command)-\(bodyOnly)") }
            #expect(sheet.performKeyEquivalent(with: event))
            host.finish?(cancel ? .alertSecondButtonReturn : .alertFirstButtonReturn)
            #expect(composer.textView?.string == (cancel ? "existing" : "existing\n\n" + preview))
            #expect(writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
        }
    }

    private func chooseMode(_ bodyOnly: Bool, in root: NSView) throws -> String {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let views = descendants(root)
        let field = try #require(views.compactMap { $0 as? NSTextView }.first {
            $0.accessibilityIdentifier() == "agent-transfer-preview"
        })
        let buttons = views.compactMap { $0 as? NSButton }
        let source = try #require(buttons.first { $0.title == L10n.text("agent.transfer.source") })
        let body = try #require(buttons.first { $0.title == L10n.text("agent.transfer.body") })
        #expect(source.state == .on && body.state == .off)
        #expect(body.frame.maxX <= (body.superview?.bounds.maxX ?? 0) && !source.frame.intersects(body.frame))
        body.performClick(nil)
        #expect(source.state == .off && body.state == .on)
        if !bodyOnly { source.performClick(nil) }
        let mask = try #require(buttons.first { $0.title == L10n.text("privacy.share.mask") })
        let pane = try #require(views.compactMap { $0 as? AgentPanePreview }.first)
        let path = try #require(views.compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == L10n.text("privacy.share.path")
        })
        let notice = try #require(views.compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "agent-transfer-redaction-notice"
        })
        #expect(mask.state == .on && path.isEnabled && path.stringValue.isEmpty && notice.isHidden)
        path.stringValue = "/original/path"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: path))
        #expect(!field.string.contains(path.stringValue) && notice.isHidden)
        // Turning masking off discloses that the additional path is no longer hidden,
        // while keeping the entered path so toggling masking back on restores it.
        mask.performClick(nil)
        #expect(!path.isEnabled && field.string.contains("token=example") && field.string.contains("/original/path"))
        #expect(!notice.isHidden && notice.stringValue == L10n.text("privacy.share.maskOffWithPath"))
        // Switching source/body preserves masking state and additional path.
        source.performClick(nil)
        #expect(mask.state == .off && path.stringValue == "/original/path" && !notice.isHidden)
        if bodyOnly { body.performClick(nil) }
        #expect(path.stringValue == "/original/path" && mask.state == .off)
        mask.performClick(nil)
        #expect(!field.string.contains(path.stringValue) && !field.string.contains("token=example") && notice.isHidden)
        path.stringValue = ""
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: path))
        return field.string
    }

    @Test func unmaskedNoticeWithoutAdditionalPathStillWarns() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let host = PreviewHost(contentRect: fixture.window.frame, styleMask: .titled, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let payload = try #require(AgentPanePayload.make(
            text: "token=synthetic", paneName: "Build", host: nil, directory: nil, command: nil, exitStatus: nil))
        AgentPanePreview.present(payload, to: "Local Agent", in: host) { _, _ in }
        let sheet = try #require(host.preview)
        let view = try #require(sheet.contentView)
        func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { descendants($0) } }
        let views = descendants(view)
        let mask = try #require(views.compactMap { $0 as? NSButton }.first {
            $0.title == L10n.text("privacy.share.mask")
        })
        let notice = try #require(views.compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "agent-transfer-redaction-notice"
        })
        mask.performClick(nil)
        #expect(!notice.isHidden && notice.stringValue == L10n.text("privacy.share.maskOff"))
        #expect(writer.chunks.isEmpty)
    }

    @Test func cancellingOrLosingTargetNeverMutatesDraftOrSendsBytes() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let host = PreviewHost(contentRect: fixture.window.frame, styleMask: .titled, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let composer = fixture.composer
        try #require(composer.offer("existing"))
        let payload = try #require(AgentPanePayload.make(
            text: "token=synthetic", paneName: "Build", host: nil, directory: nil, command: nil, exitStatus: nil))
        var targetAvailable = true
        var confirmed = false
        AgentPanePreview.present(payload, to: "Local Agent", in: host) { text, _ in
            confirmed = true
            guard targetAvailable else { return }
            _ = composer.offer(text)
        }
        let targetSessionID = fixture.session.id
        targetAvailable = false
        host.finish?(.alertFirstButtonReturn)
        #expect(confirmed && composer.textView?.string == "existing")
        #expect(fixture.session.id == targetSessionID && writer.chunks.isEmpty && !fixture.session.hasPendingPaste)

        // Private source or pane can never be resolved as an agent transfer target.
        let window = TerminalWindowController(setup: .init(isPrivate: true))
        defer {
            for tab in window.tabs { tab.split.teardown() }
            window.window?.close()
        }
        let privatePane = try #require(window.selectedTab?.split.focusedPane)
        // Without Metal 4 the pane intentionally starts no shell. Borrow the
        // fixture's session so a matching ID still exercises the privacy guard.
        let originalSession = privatePane.session
        if !MetalRenderTarget.supportsMetal4 {
            #expect(originalSession == nil)
            privatePane.session = fixture.session
        }
        defer { privatePane.session = originalSession }
        let privateSessionID = try #require(privatePane.session?.id)
        #expect(privatePane.isPrivate)
        #expect(AgentPaneTargets.candidates(in: window, excluding: privatePane, configured: "claude").isEmpty)
        let resolved = AgentPaneTargets.resolve(
            privatePane.taskNotifier.paneID, sessionID: privateSessionID, in: window, configured: "claude"
        ) { _ in
            Issue.record("Private panes must be excluded before inspecting their foreground program")
            return nil
        }
        #expect(resolved == nil)
    }

    @Test func recoverEachCancelledDraftOnce() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let composer = fixture.composer
        let suffix = String(repeating: "a", count: Paste.synchronousScanLimit)
        for text in ["first", "second"] {
            composer.show()
            try #require(composer.textView).string = text + suffix
            composer.send()
            try #require(fixture.host.commands.pasteScan != nil)
            try #require(composer.offer("new"))
            fixture.host.commands.cancelPasteScan()
        }
        composer.model.onRecover()
        #expect(composer.textView?.string == "new\n\nsecond" + suffix && composer.model.canRecover)
        composer.model.onRecover()
        composer.model.onRecover()
        #expect(composer.textView?.string == "new\n\nsecond" + suffix + "\n\nfirst" + suffix)
        #expect(!composer.model.canRecover && writer.chunks.isEmpty)
    }

    private struct RedactionControls {
        let preview: NSTextView
        let mask: NSButton
        let notice: NSTextField
    }

    private func redactionControls(in root: NSView) throws -> RedactionControls {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let views = descendants(root)
        let preview = try #require(views.compactMap { $0 as? NSTextView }.first {
            $0.accessibilityIdentifier() == "agent-transfer-preview"
        })
        let mask = try #require(views.compactMap { $0 as? NSButton }.first {
            $0.title == L10n.text("privacy.share.mask")
        })
        let notice = try #require(views.compactMap { $0 as? NSTextField }.first {
            $0.accessibilityIdentifier() == "agent-transfer-redaction-notice"
        })
        return RedactionControls(preview: preview, mask: mask, notice: notice)
    }

    @Test func disablingMaskingAndCancellingRestoresDefaultMaskingInFreshDiagnosticPreview() throws {
        let writer = PasteTestWriter()
        let fixture = try makeFixture(seams: writer.seams)
        defer { fixture.tearDown() }
        let host = PreviewHost(contentRect: fixture.window.frame, styleMask: .titled, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        let first = try #require(AgentPanePayload.make(
            text: "token=firstSecret", paneName: "Build", host: nil, directory: nil, command: nil, exitStatus: nil))
        AgentPanePreview.present(first, to: "Local Agent", in: host) { _, _ in
            Issue.record("Cancelled preview must not confirm")
        }
        let firstControls = try redactionControls(in: try #require(host.preview?.contentView))
        firstControls.mask.performClick(nil)
        #expect(firstControls.mask.state == .off && !firstControls.notice.isHidden)
        #expect(firstControls.preview.string.contains("firstSecret"))
        host.finish?(.alertSecondButtonReturn)
        #expect((fixture.composer.textView?.string ?? "") == "")

        var terminal = Terminal(rows: 8, columns: 48, scrollbackLimit: 100)
        terminal.feed(Array("\u{1B}]133;A\u{7}$ test\r\n\u{1B}]133;C\u{7}".utf8))
        terminal.feed(Array("token=secondSecret\r\nsrc/app.swift:3:1: error: bad\r\n\u{1B}]133;D;1\u{7}".utf8))
        let record = try #require(terminal.commandRecords.records.first)
        let entry = try #require(FailureDiagnostics(grid: terminal.grid, record: record).entries.first)
        let fresh = try #require(entry.agentPayload(paneName: "Build", status: 1))
        var offered: String?
        AgentPanePreview.present(fresh, to: "Local Agent", in: host) { text, _ in offered = text }
        let next = try redactionControls(in: try #require(host.preview?.contentView))
        #expect(next.mask.state == .on && next.notice.isHidden)
        #expect(!next.preview.string.contains("secondSecret") && next.preview.string.contains("token=<redacted>"))
        let expected = next.preview.string
        host.finish?(.alertFirstButtonReturn)
        #expect(offered == expected && writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
    }
}
