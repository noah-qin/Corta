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

/// IME composition (`DESIGN.md` §7.1). Routing is in
/// `TerminalView+Keyboard.swift`; committed text reaches the PTY only via
/// `insertText`; marked text never touches the grid or the PTY —
/// `MarkedTextOverlayView` draws it at the cursor.
extension TerminalView: NSTextInputClient {
    // MARK: - Marked text state

    /// The preedit state lives on the overlay: extensions have no storage.
    private var existingMarkedTextOverlay: MarkedTextOverlayView? {
        subviews.first(where: { $0 is MarkedTextOverlayView }) as? MarkedTextOverlayView
    }

    private var markedTextOverlay: MarkedTextOverlayView {
        if let existing = existingMarkedTextOverlay { return existing }
        let overlay = MarkedTextOverlayView()
        addSubview(overlay)
        return overlay
    }

    // MARK: - NSTextInputClient

    /// Committed text, the only IME output that reaches the child, via
    /// `onKeyBytes`. Plain typing commits through here too, not through
    /// `deliverBytes`, so the `keyDown` signpost is emitted here as well.
    ///
    /// An input method or a text replacement is local and of the user's
    /// choosing, but what it commits should reach a line editor no more freely
    /// than a paste: controls come off, and committed lines go through the
    /// paste funnel's warning. One typed key costs a walk over its bytes.
    func insertText(_ string: Any, replacementRange: NSRange) {
        clearMarkedText()
        guard activeCopyMode == nil else { return }
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard !text.isEmpty else { return }
        var bytes = Array(text.utf8)
        if !Paste.isPlainInput(bytes) {
            let cleaned = Paste.sanitized(text)
            if Paste.containsNewline(cleaned) {
                noteUserInput()
                onServicesInsert?(cleaned)
                return
            }
            bytes = Array(cleaned.utf8)
            guard !bytes.isEmpty else { return }
        }
        noteUserInput()
        if let event = NSApp.currentEvent { noteKeystrokeForMetrics(at: event.timestamp) }
        InputLatencySignposts.measure(.keyDown) { _ = deliverKeyBytes(bytes) }
    }

    /// Repositions and redraws the overlay; an empty string cancels.
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        pendingSequence = .init()
        resetDeliveredKeys()
        guard activeCopyMode == nil else { return }
        let attributed: NSAttributedString =
            switch string {
            case let attributed as NSAttributedString: attributed
            case let plain as String: NSAttributedString(string: plain)
            default: NSAttributedString()
            }
        guard attributed.length > 0 else {
            clearMarkedText()
            return
        }
        let overlay = markedTextOverlay
        shellOverlay.isInputComposing = true
        updateInputComposition(overlay, text: attributed,
            at: cursorRectProvider?() ?? .zero, caret: selectedRange.location)
        onInputContextChange?()
    }

    func unmarkText() {
        clearMarkedText()
    }

    /// Losing focus mid-composition discards the preedit — never commits
    /// half-composed input to the PTY.
    override func resignFirstResponder() -> Bool {
        pendingSequence = .init()
        resetDeliveredKeys()
        discardComposition()
        let accepted = super.resignFirstResponder()
        onInputContextChange?()
        return accepted
    }

    /// Tells the input method too, not only the overlay: left alone, it keeps
    /// its session and may commit the old preedit on the next focus, into
    /// whatever then has it. `discardMarkedText` cancels; it commits nothing,
    /// and an input method that commits regardless still comes through
    /// `insertText` under the usual guards.
    func discardComposition() {
        guard hasMarkedText() else { return }
        inputContext?.discardMarkedText()
        clearMarkedText()
    }

    private func clearMarkedText() {
        guard existingMarkedTextOverlay?.markedText != nil || inputCompositionRect != nil else { return }
        existingMarkedTextOverlay?.hide()
        inputCompositionRect = nil
        lastInputCompositionScreenRect = nil
        inputContext?.invalidateCharacterCoordinates()
        shellOverlay.isInputComposing = false
        onInputContextChange?()
    }

    func hasMarkedText() -> Bool {
        existingMarkedTextOverlay?.markedText != nil
    }

    func markedRange() -> NSRange {
        guard let length = existingMarkedTextOverlay?.markedText?.length else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: 0, length: length)
    }

    /// No backing store is exposed to input methods.
    func selectedRange() -> NSRange {
        guard let overlay = existingMarkedTextOverlay, overlay.markedText != nil else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: overlay.caretLocation, length: 0)
    }

    func attributedSubstring(
        forProposedRange range: NSRange, actualRange: NSRangePointer?
    ) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .underlineColor, .markedClauseSegment, .font, .foregroundColor]
    }

    /// The marked range (or terminal cursor) in screen coordinates, computed
    /// on demand and invalidated when its anchor moves.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window else { return .zero }
        let rect: CGRect
        if let overlay = existingMarkedTextOverlay, let text = overlay.markedText {
            let location = range.location == NSNotFound ? overlay.caretLocation
                : min(max(0, range.location), text.length)
            let length = min(range.length, text.length - location)
            let actual = NSRange(location: location, length: length)
            actualRange?.pointee = actual
            rect = overlay.characterRect(for: actual)
            return window.convertToScreen(overlay.convert(rect, to: nil))
        }
        guard let cell = cursorRectProvider?() else { return .zero }
        actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
        return window.convertToScreen(convert(cell, to: nil))
    }

    /// AppKit caches candidate geometry. A live provider alone does not tell
    /// the input method to query again after a resize, pane move or cursor move.
    func refreshInputCompositionGeometry() {
        guard let overlay = existingMarkedTextOverlay, let text = overlay.markedText,
            let cell = cursorRectProvider?() else { return }
        updateInputComposition(overlay, text: overlay.sourceMarkedText ?? text, at: cell, caret: overlay.caretLocation)
    }

    private func updateInputComposition(
        _ overlay: MarkedTextOverlayView, text: NSAttributedString, at cell: CGRect, caret: Int
    ) {
        if let font = preeditFontProvider?() { overlay.font = font }
        overlay.show(text, at: cell, caret: caret)
        inputCompositionRect = overlay.frame
        let rect = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        guard rect != lastInputCompositionScreenRect else { return }
        lastInputCompositionScreenRect = rect
        inputContext?.invalidateCharacterCoordinates()
    }

    func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }

    /// Commands an IME resolved instead of inserting text; forwarded so
    /// Return, Delete, Escape and arrows behave the same with any IME.
    /// Signposted like `insertText`.
    override func doCommand(by selector: Selector) {
        // The key itself, when the context answers the terminal key it is
        // handling with a command. It does that for every input source —
        // `moveWordLeft:` for ⌥←, `scrollToBeginningOfDocument:` for Home,
        // `deleteForward:`, `complete:` for F5, `noop:` for F1 — and the map
        // below dropped all but ten, so those keys never reached the child.
        // The direct translation keeps DECCKM, LNM, modifiers and the kitty
        // flags, which a selector has lost. An IME mid-composition consumes
        // such keys itself rather than answering with a command.
        if let event = keyEventInInputContext, Self.isTerminalKey(event) {
            deliverBytes(for: event)
            return
        }
        // Commands from no key in hand: a candidate window resolving Tab, or
        // one answered later than the key's own `handleEvent`.
        let bytes: [UInt8]?
        switch selector {
        case #selector(insertNewline(_:)):
            bytes = isNewLineMode?() == true ? [0x0D, 0x0A] : [0x0D]
        case #selector(deleteBackward(_:)): bytes = [0x7F]
        case #selector(cancelOperation(_:)): bytes = [0x1B]
        case #selector(moveUp(_:)): bytes = Array("\u{1B}[A".utf8)
        case #selector(moveDown(_:)): bytes = Array("\u{1B}[B".utf8)
        case #selector(moveRight(_:)): bytes = Array("\u{1B}[C".utf8)
        case #selector(moveLeft(_:)): bytes = Array("\u{1B}[D".utf8)
        // A candidate window can resolve Tab and Shift-Tab as commands. Only
        // Shift reaches here (⌘/⌃ bypass the IME), matching the unmodified
        // Shift-Tab case in `TerminalView+Keyboard.swift`.
        case #selector(insertTab(_:)): bytes = [0x09]
        case #selector(insertBacktab(_:)): bytes = Array("\u{1B}[Z".utf8)
        default: bytes = nil
        }
        guard let bytes else { return }
        noteUserInput()
        if let event = NSApp.currentEvent { noteKeystrokeForMetrics(at: event.timestamp) }
        InputLatencySignposts.measure(.keyDown) { _ = deliverKeyBytes(bytes) }
    }
}

/// Draws the preedit over the cursor cells, above the Metal layer, on the
/// terminal's background, with a caret where the IME puts it. Never takes
/// events.
///
/// The backdrop is what keeps the cells underneath out of the preedit: with
/// none, the block cursor sat over its first letter (`我 █ou` for "you"),
/// and a program that hides the cursor to draw its own — Claude Code — left
/// that cell inverted under the text, as did any text right of the cursor.
/// The pane stops drawing its cursor while a preedit is up, and this caret
/// stands in for it, at the IME's selection rather than the preedit's start.
final class MarkedTextOverlayView: NSView {
    /// The preedit with the IME's attributes; nil while hidden.
    private(set) var markedText: NSAttributedString?
    private(set) var sourceMarkedText: NSAttributedString?
    /// The caret's offset into `markedText`, in UTF-16 units, clamped to it.
    private(set) var caretLocation = 0

    /// Wide enough to see at any size, thin enough to read as a caret.
    static let caretWidth: CGFloat = 2

    /// Re-pointed at the current size on each `show`
    /// (`TerminalView.preeditFontProvider`).
    var font = NSFont.monospacedSystemFont(
        ofSize: TerminalPaneViewController.defaultFontSize, weight: TerminalFont.systemWeight)

    /// The renderer's text colour, read live so it follows theme and
    /// appearance.
    private var textColor: NSColor {
        let color = TerminalColorPalette.defaultForeground
        return NSColor(
            srgbRed: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z),
            alpha: CGFloat(color.w))
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Without its own layer it can't composite over the hosting view's
        // Metal layer.
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        isHidden = true
    }

    /// Shows the preedit at `cell` (current size, from the provider), at
    /// least a cell wide and clamped to the pane: AppKit doesn't clip
    /// subviews, so it would paint over a split's divider. `caret` is the
    /// IME's selection; `NSNotFound` or past the end puts it at the end.
    func show(_ attributed: NSAttributedString, at cell: CGRect, caret: Int = NSNotFound) {
        let foreground = TerminalColorPalette.defaultForeground
        let textChanged = sourceMarkedText != attributed || renderedFont != font || renderedForeground != foreground
        let previousCaret = caretLocation
        if textChanged {
            sourceMarkedText = attributed.copy() as? NSAttributedString
            let display = displayString(for: attributed)
            markedText = display
            renderedFont = font
            renderedForeground = foreground
            textSize = display.size()
        }
        caretLocation = caret == NSNotFound ? attributed.length : min(max(0, caret), attributed.length)
        if textChanged || caretLocation != previousCaret {
            caretX = caretLocation == 0 ? 0 : ceil(markedText?.attributedSubstring(
                from: NSRange(location: 0, length: caretLocation)).size().width ?? 0)
            needsDisplay = true
        }
        let available = superview.map { max(0, $0.bounds.maxX - cell.minX) }
            ?? .greatestFiniteMagnitude
        let nextFrame = CGRect(
            x: cell.minX, y: cell.minY,
            width: min(
                max(ceil(textSize.width) + Self.caretWidth, cell.width),
                max(cell.width, available)),
            height: max(cell.height, ceil(textSize.height)))
        if frame != nextFrame {
            if frame.size != nextFrame.size { needsDisplay = true }
            frame = nextFrame
        }
        isHidden = false
    }

    private var renderedFont: NSFont?
    private var renderedForeground: SIMD4<Float>?
    private var textSize = CGSize.zero
    private(set) var caretX: CGFloat = 0

    /// Character-range geometry uses the same attributed shaping as the preedit.
    /// Clamp the caret to the visible overlay near the pane's right edge.
    func characterRect(for range: NSRange) -> CGRect {
        guard let text = markedText else { return .zero }
        let x = range.location == caretLocation ? caretX :
            ceil(text.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width)
        let end = range.length == 0 ? x :
            ceil(text.attributedSubstring(from: NSRange(location: 0, length: NSMaxRange(range))).size().width)
        let left = min(x, max(0, bounds.width - Self.caretWidth))
        return CGRect(x: left, y: 0,
            width: min(max(Self.caretWidth, end - x), bounds.width - left), height: bounds.height)
    }

    func hide() {
        markedText = nil
        sourceMarkedText = nil
        isHidden = true
    }

    /// Fills in font and colour only where the IME set none.
    private func displayString(for attributed: NSAttributedString) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: attributed)
        // Collect first: no mutation mid-enumeration.
        var additions: [(NSRange, [NSAttributedString.Key: Any])] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            var defaults: [NSAttributedString.Key: Any] = [:]
            if attributes[.font] == nil { defaults[.font] = font }
            if attributes[.foregroundColor] == nil { defaults[.foregroundColor] = textColor }
            if !defaults.isEmpty { additions.append((range, defaults)) }
        }
        for (range, defaults) in additions {
            text.addAttributes(defaults, range: range)
        }
        return text
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let markedText else { return }
        func color(_ components: SIMD4<Float>) -> NSColor {
            NSColor(srgbRed: CGFloat(components.x), green: CGFloat(components.y), blue: CGFloat(components.z), alpha: 1)
        }
        color(TerminalColorPalette.defaultBackground).setFill()
        bounds.fill()
        // Centred in the cell; AppKit draws the underline.
        let y = max(0, (bounds.height - textSize.height) / 2)
        markedText.draw(at: NSPoint(x: 0, y: y))
        color(TerminalColorPalette.cursorColor).setFill()
        CGRect(
            x: min(caretX, bounds.width - Self.caretWidth), y: 0,
            width: Self.caretWidth, height: bounds.height
        ).fill()
    }
}
