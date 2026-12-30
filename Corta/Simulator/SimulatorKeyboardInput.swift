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

/// These are physical editing keys even when an input source gives them
/// empty characters. Both Return keys perform the guest's Enter action.
nonisolated enum SimulatorEditingKey: UInt16, CaseIterable {
    case returnKey = 36
    case keypadEnter = 76
    case backspace = 51
    case forwardDelete = 117
    case tab = 48
    case escape = 53
    case up = 126
    case down = 125
    case left = 123
    case right = 124

    var isEnter: Bool { self == .returnKey || self == .keypadEnter }

    var keyboardUsage: UInt32 {
        switch self {
        case .returnKey, .keypadEnter: 40
        case .backspace: 42
        case .forwardDelete: 76
        case .tab: 43
        case .escape: 41
        case .up: 82
        case .down: 81
        case .left: 80
        case .right: 79
        }
    }

    var android: (key: String, keyCode: Int) {
        switch self {
        case .returnKey, .keypadEnter: ("Enter", 66)
        case .backspace: ("Backspace", 67)
        case .forwardDelete: ("Delete", 112)
        case .tab: ("Tab", 61)
        case .escape: ("Escape", 111)
        case .up: ("ArrowUp", 19)
        case .down: ("ArrowDown", 20)
        case .left: ("ArrowLeft", 21)
        case .right: ("ArrowRight", 22)
        }
    }
}

/// A first responder for the capture session alone. Let the active Mac
/// input source compose text without offering it to the terminal underneath.
@MainActor
final class SimulatorKeyboardInput: NSTextView {
    var modifierDevice: String?
    var androidSupportsKeyDuration: Bool?
    weak var previousResponder: NSResponder?
    var onCommit: ((String) -> Void)?
    var keystrokes: [(isRelease: Bool, send: @MainActor () async throws -> Void)] = []
    private var didCommit = false
    private var finishingCommit = false
    private var interpretedKeys = Set<UInt16>()

    static func make() -> SimulatorKeyboardInput {
        let editor = SimulatorKeyboardInput(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        editor.drawsBackground = false
        editor.alphaValue = 0
        editor.isRichText = false
        editor.allowsUndo = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.writingToolsBehavior = .none
        editor.setAccessibilityElement(false)
        return editor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func insertText(_ value: Any, replacementRange: NSRange) {
        // NSTextView may call insertText again with the uncommitted spelling
        // when unmarking (for example "zhong" before the chosen character).
        guard !finishingCommit else { return }
        finishingCommit = true
        defer { finishingCommit = false }
        let text = (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
        didCommit = true
        unmarkText()
        string = ""
        if !text.isEmpty { onCommit?(text) }
    }

    // Commands which are not part of composition still travel as hardware keys.
    override func doCommand(by selector: Selector) {}

    func interpret(_ event: NSEvent) -> Bool {
        if event.type == .keyUp { return interpretedKeys.remove(event.keyCode) != nil }
        guard event.type == .keyDown else { return false }
        let composing = hasMarkedText()
        if !event.isARepeat { interpretedKeys.remove(event.keyCode) }
        if event.isARepeat, !composing, let key = SimulatorEditingKey(rawValue: event.keyCode) {
            // After an IME accepts a candidate, its held key still belongs
            // to the editor. Never submit repeatedly on a held Return.
            if interpretedKeys.contains(event.keyCode) || key.isEnter { return true }
        }
        guard composing || Self.isText(event) else { return false }
        didCommit = false
        interpretKeyEvents([event])
        if composing || didCommit || hasMarkedText() {
            interpretedKeys.insert(event.keyCode)
            return true
        }
        return false
    }

    static func isText(_ event: NSEvent) -> Bool {
        guard SimulatorEditingKey(rawValue: event.keyCode) == nil,
            event.modifierFlags.isDisjoint(with: [.command, .control]),
            let text = event.characters else { return false }
        // An empty character string can be a dead key.
        return text.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
        }
    }

    /// DTU receives one complete stroke per press. A Mac key-up must
    /// never issue another press, even after focus or modifiers changed.
    static func keyboardUsage(for event: NSEvent) -> UInt32? {
        guard event.type == .keyDown else { return nil }
        if let key = SimulatorEditingKey(rawValue: event.keyCode) { return key.keyboardUsage }
        guard let text = event.charactersIgnoringModifiers?.lowercased(),
            text.utf8.count == 1, let byte = text.utf8.first, (32...126).contains(byte)
        else { return nil }
        return try? SimulatorAutomation.keyboardStrokes(text).first?.0
    }

    func detach() {
        onCommit = nil
        keystrokes.removeAll()
        inputContext?.discardMarkedText()
        unmarkText()
        string = ""
        if let window, window.firstResponder === self {
            let previous = previousResponder as? NSView
            window.makeFirstResponder(previous?.window === window ? previous : nil)
        }
        removeFromSuperview()
    }
}
