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
import CoreText
import CortaTerminal

extension CommandHistoryModel {
    /// Whether Run may send Return after `text`: the row drew this very
    /// text, and all of it.
    nonisolated static func runs(_ text: String, shown: String?, shownWidth: CGFloat?) -> Bool {
        // A shell can distinguish different byte spellings of the same Unicode path.
        guard let shown, text.utf8.elementsEqual(shown.utf8) else { return false }
        return runsAsShown(text, shownWidth: shownWidth)
    }

    /// One line that fit where the row drew it. Wider, the row's tail
    /// truncation hid the end — `make test` padded out to a payload — so it
    /// is filled instead. Measured, not counted: a wide character takes two
    /// columns, and the column is as wide as the window leaves it. No width
    /// reported yet is not shown. Control, line-separator and concealing
    /// scalars (including tabs, CR/LF, ANSI escapes, bidi overrides and
    /// zero-width characters) cannot be verified as displayed.
    nonisolated static func runsAsShown(_ text: String, shownWidth: CGFloat?) -> Bool {
        guard let shownWidth, shownWidth.isFinite, shownWidth > 0, !text.isEmpty,
            !text.unicodeScalars.contains(where: { scalar in
                let value = scalar.value
                return value < 0x20 || value == 0x7F || (0x80...0x9F).contains(value)
                    || value == 0x2028 || value == 0x2029 || ConcealingScalars.contains(value)
            })
        else { return false }
        let width = commandWidth(text)
        return width > 0 && width <= shownWidth
    }

    /// The row's command text width, as `commandFont` lays it out.
    nonisolated static func commandWidth(_ text: String) -> CGFloat {
        // Keep the font on the line itself. NSStringDrawing can raise an
        // exception while copying attributes for a fallback glyph (U+3000).
        // The typographic advance includes spaces at the end of the row.
        guard !text.isEmpty, let content = CFAttributedStringCreateMutable(nil, 0) else { return 0 }
        CFAttributedStringReplaceString(content, CFRange(location: 0, length: 0), text as CFString)
        let range = CFRange(location: 0, length: CFAttributedStringGetLength(content))
        CFAttributedStringSetAttribute(content, range, kCTFontAttributeName, commandFont())
        let line = CTLineCreateWithAttributedString(content)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The command column's font, one for drawing and measuring.
    nonisolated static func commandFont() -> NSFont {
        .monospacedSystemFont(ofSize: 12, weight: .regular)
    }
}
