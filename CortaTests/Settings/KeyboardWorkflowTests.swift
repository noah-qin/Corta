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

/// No global registration, application activation, ordered-in window or PTY.
@MainActor
struct KeyboardWorkflowTests {
    private let prefix = Shortcut("k", [.control, .command])

    @Test func recallIsOptInAndDoesNotReserveTextOrDeadKeys() {
        #expect(Configuration().recallHotKey == nil)
        #expect(RecallHotKey.isRegistrable(Shortcut(" ", .option)))
        #expect(RecallHotKey.isRegistrable(prefix))
        for key in [Shortcut(" ", []), Shortcut("e", .option), Shortcut("a", .shift),
                    Shortcut("🙂", .command), Shortcut("ab", .command)] {
            #expect(!RecallHotKey.isRegistrable(key))
        }
        let invalid = Configuration.parse("recall-hotkey = alt+e")
        #expect(invalid.configuration.recallHotKey == nil)
        #expect(invalid.unknown.first?.0 == "recall-hotkey")
        let enabled = Configuration.parse("recall-hotkey = ctrl+cmd+k").configuration
        #expect(enabled.recallHotKey == prefix)
        #expect(Configuration.parse(enabled.serialized()).configuration == enabled)
        #expect(Configuration.parse(enabled.serialized() + "\nrecall-hotkey = off").configuration.recallHotKey == nil)
    }

    @Test func recallDoesNotClaimAnAppBindingOrEitherSequenceStroke() {
        let suffix = Shortcut("y", [.control, .command])
        #expect(RecallHotKey.isRegistrable(suffix))
        #expect(!TerminalRecall.conflicts(suffix, in: Configuration()))
        let config = Configuration.parse("sequence.split-down = ctrl+cmd+k > ctrl+cmd+y").configuration
        #expect(TerminalRecall.conflicts(prefix, in: config))
        #expect(TerminalRecall.conflicts(suffix, in: config))
        #expect(TerminalRecall.conflicts(Shortcut("t", .command), in: config))
        #expect(!TerminalRecall.conflicts(Shortcut(" ", .option), in: config))
        #expect(TerminalRecall.conflicts(Shortcut("\t", .control), in: config))
        #expect(TerminalRecall.conflicts(Shortcut("\t", [.control, .shift]), in: config))
        let copyMode = Configuration.parse("bind.keyboard-copy-mode = ctrl+cmd+k").configuration
        #expect(TerminalRecall.conflicts(prefix, in: copyMode))
    }

    @Test func recallRecordsPhysicalPositionsWhileAppShortcutsFollowTheLayout() {
        let azerty = Self.event("a", modifiers: .command, keyCode: 12)
        #expect(Shortcut.eventKey(azerty) == "a")
        #expect(RecallHotKey.recordedKey(for: azerty) == "q")
        #expect(RecallHotKey.keyCode(for: "q") == UInt32(azerty.keyCode))
        let shifted = Self.event("+", modifiers: [.command, .shift], keyCode: 24)
        #expect(RecallHotKey.recordedKey(for: shifted) == "=")
        let keypad = Self.event("1", modifiers: .command, keyCode: 83)
        #expect(RecallHotKey.recordedKey(for: keypad) == nil)
    }

    @Test func namedKeysMatchRecordingAndSequenceInputWithoutChangingTerminalBytes() throws {
        let deletion = Self.event("\u{7F}", modifiers: [], keyCode: 51)
        let backtab = Self.event("\u{19}", modifiers: .shift, keyCode: 48)
        for (event, name) in [(deletion, "delete"), (backtab, "shift+tab")] {
            let shortcut = try #require(Shortcut.parse(name))
            #expect(shortcut.matches(event))
            #expect(RecallHotKey.recordedKey(for: event) == shortcut.key)
            let bindings = Configuration.parse("sequence.split-down = ctrl+cmd+k > \(name)").configuration.keybindings
            var state = ShortcutSequence.State()
            _ = state.advance(prefix, at: 1, bindings: bindings)
            let key = try #require(Shortcut.eventKey(event))
            let matched = state.advance(Shortcut(key, event.modifierFlags), at: 1.1, bindings: bindings)
            #expect(matched == .run(.splitDown))
        }
        #expect(TerminalView.bytes(for: deletion) == [0x7F])
    }

    @Test func recallUsesOnlyLiveEligibleWindowsEvenWhenMinimized() {
        #expect(TerminalRecall.choose(recent: 2, frontToBack: [1, 2], candidates: [1, 2]) == 2)
        #expect(TerminalRecall.choose(recent: 3, frontToBack: [3, 1, 2], candidates: [1, 2]) == 1)
        #expect(TerminalRecall.choose(recent: nil, frontToBack: [], candidates: [2]) == 2)
        #expect(TerminalRecall.choose(recent: 1, frontToBack: [1], candidates: []) == nil)
    }

    @Test func recallReturnsOnlyFromTheSameActiveEligibleWindow() {
        #expect(TerminalRecall.canReturn(active: true, key: 2, recalled: 2, candidates: [1, 2]))
        #expect(!TerminalRecall.canReturn(active: false, key: 2, recalled: 2, candidates: [1, 2]))
        #expect(!TerminalRecall.canReturn(active: true, key: 1, recalled: 2, candidates: [1, 2]))
        #expect(!TerminalRecall.canReturn(active: true, key: 2, recalled: 2, candidates: [1]))
        #expect(!TerminalRecall.canReturn(active: true, key: nil, recalled: nil, candidates: [1]))
    }

    @Test func recallAvailabilityDistinguishesStatesWithoutLeakingPrivateWindows() {
        let key = Shortcut("k", [.control, .command])
        let privateOnly: [TerminalRecall.WindowSnapshot] = [
            .init(id: 99, isPrivate: true, busyForMerge: false),
        ]
        let mergingOrdinary: [TerminalRecall.WindowSnapshot] = [
            .init(id: 1, isPrivate: false, busyForMerge: true),
            .init(id: 99, isPrivate: true, busyForMerge: false),
        ]
        let readyWithPrivate: [TerminalRecall.WindowSnapshot] = [
            .init(id: 1, isPrivate: false, busyForMerge: false),
            .init(id: 99, isPrivate: true, busyForMerge: false),
        ]

        #expect(TerminalRecall.evaluateAvailability(.init(
            configured: nil, registered: nil, conflicts: false, registrable: true,
            windows: [], isTerminating: false, isAskingToTerminate: false, hasModalWindow: false)) == .unconfigured)
        #expect(TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: nil, conflicts: true, registrable: true,
            windows: readyWithPrivate, isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
            == .invalidShortcut)
        #expect(TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: nil, conflicts: false, registrable: true,
            windows: readyWithPrivate, isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
            == .registrationFailed)

        let noneState = TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: key, conflicts: false, registrable: true,
            windows: [], isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        let privateState = TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: key, conflicts: false, registrable: true,
            windows: privateOnly, isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        #expect(noneState == .noRecallableWindow && privateState == .noRecallableWindow)
        #expect(KeyboardOptionsView.feedback(for: noneState).text
            == KeyboardOptionsView.feedback(for: privateState).text)
        #expect(!KeyboardOptionsView.feedback(for: privateState).text.lowercased().contains("private"))

        let mergingState = TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: key, conflicts: false, registrable: true,
            windows: mergingOrdinary, isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        let modalState = TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: key, conflicts: false, registrable: true,
            windows: readyWithPrivate, isTerminating: false, isAskingToTerminate: false, hasModalWindow: true))
        let readyState = TerminalRecall.evaluateAvailability(.init(
            configured: key, registered: key, conflicts: false, registrable: true,
            windows: readyWithPrivate, isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        #expect(mergingState == .temporarilyUnavailable && modalState == .temporarilyUnavailable)
        #expect(readyState == .ready)
    }

    @Test func recallDecisionNeverSelectsPrivateWindow() {
        let secretDecision = TerminalRecall.decide(.init(
            active: false, key: nil, recalled: nil, hasPrevious: false, recent: "PRIVATE-SECRET-TITLE",
            frontToBack: ["PRIVATE-SECRET-TITLE"],
            windows: [.init(id: "PRIVATE-SECRET-TITLE", isPrivate: true, busyForMerge: false)],
            isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        #expect(secretDecision == .unavailable(.noRecallableWindow))

        let ordinaryDecision = TerminalRecall.decide(.init(
            active: false, key: nil, recalled: nil, hasPrevious: false, recent: "PRIVATE-SECRET-TITLE",
            frontToBack: ["PRIVATE-SECRET-TITLE", "ORDINARY-1"],
            windows: [
                .init(id: "PRIVATE-SECRET-TITLE", isPrivate: true, busyForMerge: false),
                .init(id: "ORDINARY-1", isPrivate: false, busyForMerge: false),
            ],
            isTerminating: false, isAskingToTerminate: false, hasModalWindow: false))
        #expect(ordinaryDecision == .recall("ORDINARY-1"))
    }

    @Test func independentOptionsPreserveLegacyAndComposedText() {
        let left: NSEvent.ModifierFlags = [.option, .init(rawValue: 0x20)]
        let right: NSEvent.ModifierFlags = [.option, .init(rawValue: 0x40)]
        var config = Configuration.parse("option-as-meta = true").configuration
        #expect(config.sendsMeta(left))
        #expect(config.sendsMeta(right))
        config.rightOption = .text
        #expect(config.sendsMeta(left))
        #expect(!config.sendsMeta(right))
        #expect(config.sendsMeta(.option))
        #expect(!config.sendsMeta(.command))
        #expect(config.sendsMeta(left.union(right)))
        config.leftOption = .meta
        config.optionAsMeta = false
        #expect(Configuration.parse(config.serialized()).configuration == config)
        let event = Self.event("ƒ", ignoring: "f", modifiers: .option)
        #expect(!TerminalView.routesEventThroughIME(event, optionAsMeta: config.sendsMeta(left)))
        #expect(TerminalView.bytes(for: event, optionAsMeta: config.sendsMeta(left)) == [0x1B, 0x66])
        #expect(TerminalView.routesEventThroughIME(event, optionAsMeta: config.sendsMeta(right)))
        #expect(TerminalView.bytes(for: event, optionAsMeta: config.sendsMeta(right)) == Array("ƒ".utf8))
    }

    @Test func sequencesRoundTripAndLeaveSingleBindingsIntact() {
        let parsed = Configuration.parse("""
        sequence.split-right = ctrl+cmd+k > r
        sequence.split-down = ctrl+cmd+k > d
        sequence.new-tab = ctrl+b > t
        sequence.new-window = x > y
        sequence.find = cmd+k > escape
        """)
        #expect(parsed.unknown.count == 3)
        #expect(parsed.configuration.keybindings[.splitRight] == Shortcut("d", .command))
        #expect(parsed.configuration.keybindings.displayText(for: .splitRight) == "⌘D · ⌃⌘K → R")
        #expect(Configuration.parse(parsed.configuration.serialized()).configuration == parsed.configuration)
        var state = ShortcutSequence.State()
        let bindings = parsed.configuration.keybindings
        let waiting = state.advance(prefix, at: 5, bindings: bindings)
        let held = state.advance(prefix, at: 5.1, bindings: bindings, repeating: true)
        let matched = state.advance(Shortcut("d", []), at: 5.2, bindings: bindings)
        #expect(waiting == .waiting)
        #expect(held == .consume)
        #expect(matched == .run(.splitDown))
        #expect(!state.isWaiting)
    }

    @Test func sequenceCancelsForEscapeTimeoutMismatchOrAnExistingBinding() {
        var bindings = Configuration.parse("sequence.split-down = ctrl+cmd+k > d").configuration.keybindings
        var state = ShortcutSequence.State()
        _ = state.advance(prefix, at: 1, bindings: bindings)
        let timeout = state.advance(Shortcut("d", []), at: 3, bindings: bindings)
        #expect(timeout == .pass)
        _ = state.advance(prefix, at: 4, bindings: bindings)
        let mismatch = state.advance(Shortcut("r", []), at: 4.1, bindings: bindings)
        #expect(mismatch == .pass)
        _ = state.advance(prefix, at: 5, bindings: bindings)
        let escape = state.advance(Shortcut("\u{1B}", []), at: 5.1, bindings: bindings)
        #expect(escape == .consume)
        _ = state.advance(prefix, at: 5.2, bindings: bindings)
        let repeated = state.advance(Shortcut("d", []), at: 5.3, bindings: bindings, repeating: true)
        #expect(repeated == .pass)
        #expect(!state.isWaiting)
        bindings[.copy] = prefix
        let claimed = state.advance(prefix, at: 6, bindings: bindings)
        #expect(claimed == .pass)
        #expect(!state.isWaiting)
    }

    @Test func markedTextAndTUIControlsNeverStartASequence() {
        let view = TerminalViewIMETests.makeView()
        let bindings = Configuration.parse("sequence.split-down = ctrl+cmd+k > d").configuration.keybindings
        view.keybindings = { bindings }
        let tmux = Self.event("b", modifiers: .control)
        let vim = Self.event("[", modifiers: .control)
        #expect(!view.handleSequence(tmux))
        #expect(!view.handleSequence(vim))
        #expect(TerminalView.bytes(for: tmux) == [0x02])
        #expect(TerminalView.bytes(for: vim) == [0x1B])
        view.setMarkedText(
            "zhong", selectedRange: NSRange(location: 5, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.handleSequence(Self.event("k", modifiers: [.control, .command])))
        #expect(view.hasMarkedText())
        #expect(!view.pendingSequence.isWaiting)
    }

    @Test func fontReportDistinguishesPrimaryFallbackAndMissingGlyphs() throws {
        var style = FontStyle()
        style.family = "Menlo"
        let report = FontDiagnostics(style: style, size: 13, scale: 2)
        let latin = try #require(report.probes.first)
        #expect(latin.names == [report.primary])
        #expect(!latin.fallback)
        let han = try #require(report.probes.first { $0.character == "界" })
        #expect(han.fallback && !han.names.isEmpty)
        #expect(report.probes.suffix(3).map(\.character) == FontDiagnostics.symbols)
        #expect(report.text.contains("U+F120"))
        style.options.fallback = false
        let strict = FontDiagnostics(style: style, size: 13, scale: 2)
        #expect(strict.probes.first { $0.character == "界" }?.names.isEmpty == true)
    }

    private static func event(
        _ text: String, ignoring: String? = nil, modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 0
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 1, windowNumber: 0, context: nil,
            characters: text, charactersIgnoringModifiers: ignoring ?? text, isARepeat: false, keyCode: keyCode)!
    }
}

extension KeyboardWorkflowTests {
    @Test func startingCompositionCancelsAnAlreadyPendingSequence() {
        let view = TerminalViewIMETests.makeView()
        let bindings = Configuration.parse("sequence.split-right = ctrl+cmd+k > r").configuration.keybindings
        view.keybindings = { bindings }
        var bytes: [UInt8] = []
        view.onKeyBytes = { bytes += $0 }
        let first = view.pendingSequence.advance(prefix, at: 1, bindings: bindings)
        #expect(first == .waiting)
        let replacement = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: replacement)
        #expect(!view.pendingSequence.isWaiting && bytes.isEmpty)
        view.insertText("你", replacementRange: replacement)
        #expect(!view.handleSequence(Self.event("r", modifiers: [])))
        #expect(bytes == Array("你".utf8))
    }
}
