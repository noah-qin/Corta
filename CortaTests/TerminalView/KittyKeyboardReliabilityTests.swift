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
import CortaTerminal
import Foundation
import Testing

@testable import Corta

/// Regressions for Kitty press/release pairing across backpressure, focus loss,
/// modifier release ordering, and session replacement (B03).
@MainActor
struct KittyKeyboardReliabilityTests {
    private func keyEvent(
        type: NSEvent.EventType,
        characters: String,
        ignoring: String? = nil,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: characters,
            charactersIgnoringModifiers: ignoring ?? characters,
            isARepeat: isRepeat, keyCode: keyCode))
    }

    @Test("resignFirstResponder clears delivered presses so later keyUp sends no release")
    func focusLossClearsDeliveredPresses() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.keyboardEnhancements = { [.disambiguate, .reportEventTypes] }
        var sent: [[UInt8]] = []
        view.onKeyBytes = { sent.append($0) }

        let down = try keyEvent(type: .keyDown, characters: "\u{1B}", keyCode: 53)
        let up = try keyEvent(type: .keyUp, characters: "\u{1B}", keyCode: 53)
        view.deliverBytes(for: down)
        #expect(sent.count == 1)
        _ = view.resignFirstResponder()
        view.keyUp(with: up)
        #expect(sent.count == 1, "release after focus loss must not be sent")
    }

    @Test("releasing Ctrl before i still emits Kitty release for Ctrl+I")
    func releasingModifierBeforeKeyStillEmitsRelease() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.keyboardEnhancements = { [.disambiguate, .reportEventTypes] }
        var sent: [[UInt8]] = []
        view.onKeyBytes = { sent.append($0) }

        let down = try keyEvent(
            type: .keyDown, characters: "\t", ignoring: "i", keyCode: 34, modifiers: [.control])
        let upAfterCtrl = try keyEvent(
            type: .keyUp, characters: "i", ignoring: "i", keyCode: 34, modifiers: [])
        view.deliverBytes(for: down)
        view.keyUp(with: upAfterCtrl)
        #expect(sent.count == 2)
        #expect(sent.last == Array("\u{1B}[105;1:3u".utf8))
    }

    @Test("plain Return pressed then released while Option is held sends no spurious Kitty release")
    func plainReturnWithLateOptionSendsNoRelease() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.keyboardEnhancements = { [.disambiguate, .reportEventTypes] }
        var sent: [[UInt8]] = []
        view.onKeyBytes = { sent.append($0) }

        let down = try keyEvent(type: .keyDown, characters: "\r", keyCode: 36, modifiers: [])
        let upWithOption = try keyEvent(type: .keyUp, characters: "\r", keyCode: 36, modifiers: [.option])
        view.deliverBytes(for: down)
        view.keyUp(with: upWithOption)
        #expect(sent == [[0x0D]])
    }

    @Test("backpressured press suppresses repeat and release; accepted press survives backpressured repeat")
    func backpressurePreventsUnmatchedRepeatAndRelease() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.keyboardEnhancements = { [.disambiguate, .reportEventTypes] }
        var accept = false
        var sent: [[UInt8]] = []
        view.onKeyWrite = { bytes in
            guard accept else { return false }
            sent.append(bytes)
            return true
        }
        let down = try keyEvent(type: .keyDown, characters: "\u{1B}", keyCode: 53)
        let rep = try keyEvent(type: .keyDown, characters: "\u{1B}", keyCode: 53, isRepeat: true)
        let up = try keyEvent(type: .keyUp, characters: "\u{1B}", keyCode: 53)

        // Rejected press: repeat and release must both be suppressed.
        view.deliverBytes(for: down)
        accept = true
        view.deliverBytes(for: rep)
        view.keyUp(with: up)
        #expect(sent.isEmpty)

        // Accepted press + rejected repeat: release must still be delivered.
        view.deliverBytes(for: down)
        accept = false
        view.deliverBytes(for: rep)
        accept = true
        view.keyUp(with: up)
        #expect(sent.count == 2)
    }

    @Test("session switch prevents delivering stale release to new session")
    func sessionSwitchDropsStaleRelease() throws {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.keyboardEnhancements = { [.disambiguate, .reportEventTypes] }
        var currentSession = UUID()
        view.keySessionID = { currentSession }
        var sent: [[UInt8]] = []
        view.onKeyWrite = { sent.append($0); return true }

        let down = try keyEvent(type: .keyDown, characters: "\u{1B}", keyCode: 53)
        let rep = try keyEvent(type: .keyDown, characters: "\u{1B}", keyCode: 53, isRepeat: true)
        let up = try keyEvent(type: .keyUp, characters: "\u{1B}", keyCode: 53)
        view.deliverBytes(for: down)
        currentSession = UUID()
        view.deliverBytes(for: rep)
        view.keyUp(with: up)
        #expect(sent.count == 1)
    }
}
