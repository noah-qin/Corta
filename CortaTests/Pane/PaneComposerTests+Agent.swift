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
            if !cancel, ProcessInfo.processInfo.environment["CORTA_SHOTS"] != nil {
                let png = try capture(sheet, in: view)
                Attachment.record(png, named: "agent-\(command)-\(bodyOnly).png")
            }
            #expect(sheet.performKeyEquivalent(with: event))
            host.finish?(cancel ? .alertSecondButtonReturn : .alertFirstButtonReturn)
            #expect(composer.textView?.string == (cancel ? "existing" : "existing\n\n" + preview))
            #expect(writer.chunks.isEmpty && !fixture.session.hasPendingPaste)
        }
    }

    private func capture(_ sheet: NSWindow, in view: NSView) throws -> Data {
        sheet.displayIfNeeded()
        let frame = view.superview ?? view
        let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        // A hidden sheet has no compositor behind its translucent material.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        frame.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            frame.bounds.fill()
            frame.displayIgnoringOpacity(frame.bounds, in: context)
        }
        return try #require(bitmap.representation(using: .png, properties: [:]))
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
        #expect(mask.state == .on && path.isEnabled && path.stringValue.isEmpty)
        path.stringValue = "/original/path"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: path))
        #expect(!field.string.contains(path.stringValue))
        mask.performClick(nil)
        #expect(!path.isEnabled && field.string.contains("token=example") && field.string.contains("/original/path"))
        mask.performClick(nil)
        #expect(!field.string.contains(path.stringValue) && !field.string.contains("token=example"))
        path.stringValue = ""
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: path))
        return field.string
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
}
