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
struct PastePreviewTests {
    @Test(arguments: [460, 260])
    func firstLayoutStartsAtFirstLineAndLaterLayoutKeepsReadingPosition(width: Int) throws {
        var lines = (1...4_096).map { String(format: "C%04d", $0) }
        lines[1] += String(repeating: "中文 Langtext ", count: 80)
        lines[4_095] += " END"
        let box = PaneCommands.pastePreview(lines.joined(separator: "\n"))
        #expect(box.frame.height == 160)
        box.frame.size.width = CGFloat(width)
        let scroll = try #require(box.contentView as? NSScrollView)
        let preview = try #require(scroll.documentView as? NSTextView)
        #expect(!preview.isEditable && preview.isSelectable)
        #expect(preview.string.hasPrefix("C0001\n"))
        try #require(preview.string.hasSuffix("C4096 END"))

        // Reproduce a displaced selection before AppKit attaches the accessory.
        let middle = (preview.string as NSString).range(of: "C1557")
        preview.setSelectedRange(middle)
        preview.scrollRangeToVisible(middle)
        let alert = NSAlert()
        alert.accessoryView = box
        alert.layout()
        box.layoutSubtreeIfNeeded()
        #expect(preview.selectedRange() == NSRange(location: 0, length: 0))
        #expect(scroll.documentVisibleRect.minY == 0)
        #expect(scroll.documentVisibleRect.height > preview.textContainerInset.height)

        // Presentation can displace the viewport after accessory layout.
        preview.scrollRangeToVisible(middle)
        try #require(scroll.documentVisibleRect.minY > 0)
        scroll.viewWillDraw()
        #expect(scroll.documentVisibleRect.minY == 0)

        let last = (preview.string as NSString).range(of: "C4096 END")
        preview.setSelectedRange(last)
        preview.scrollRangeToVisible(last)
        #expect(scroll.documentVisibleRect.minY > 0)
        box.frame.size.height += 12
        scroll.needsLayout = true
        box.layoutSubtreeIfNeeded()
        scroll.viewWillDraw()
        #expect(preview.selectedRange() == last)
        #expect(scroll.documentVisibleRect.minY > 0)
    }

    @Test func previewMarkersAndLimitLeaveDeliveryBytesIntact() {
        let text = "C0001\u{202E}" + String(repeating: "x", count: 65_530) + "\nC4096 END"
        let preview = Paste.visiblePreview(text)
        #expect(preview == "C0001⟦U+202E⟧" + String(repeating: "x", count: 65_530) + "\n…")
        let chunks = Paste.chunks(for: Paste.sanitized(text), bracketedPasteEnabled: false)
        #expect(chunks.joined().elementsEqual(text.utf8))
    }
}
