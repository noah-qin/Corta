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

/// A two-stroke binding stored alongside the normal menu shortcut. Command
/// is required on the prefix so no bare text, tmux prefix or Vim control
/// sequence is delayed. A second stroke outside the window is ordinary input.
nonisolated struct ShortcutSequence: Equatable, Sendable {
    let prefix: Shortcut
    let suffix: Shortcut

    init?(_ value: String) {
        let parts = value.components(separatedBy: ">")
        guard parts.count == 2,
            let first = Shortcut.parse(parts[0]), first.modifiers.contains(.command),
            let second = Shortcut.parse(parts[1]), second.key != "\u{1B}"
        else { return nil }
        prefix = first
        suffix = second
    }

    var text: String { prefix.text + " > " + suffix.text }
    var displayText: String { prefix.displayText + " → " + suffix.displayText }

    enum Decision: Equatable {
        case pass, consume, waiting, run(TerminalCommand)
    }

    struct State {
        private var prefix: Shortcut?
        private var deadline: TimeInterval = 0
        var isWaiting: Bool { prefix != nil }

        mutating func advance(_ key: Shortcut, at now: TimeInterval, bindings: Keybindings,
                              repeating: Bool = false) -> Decision {
            if let prefix, now <= deadline {
                if repeating, key == prefix { return .consume }
                self.prefix = nil
                if repeating { return .pass }
                if key.key == "\u{1B}" { return .consume }
                if let command = TerminalCommand.allCases.first(where: {
                    guard let binding = bindings.sequences[$0] else { return false }
                    return binding.prefix == prefix && binding.suffix == key
                }) { return .run(command) }
            }
            prefix = nil
            guard !repeating, bindings.sequences.values.contains(where: { $0.prefix == key }),
                !TerminalCommand.allCases.contains(where: { bindings[$0] == key }) else { return .pass }
            prefix = key
            deadline = now + 1.25
            return .waiting
        }
    }
}

nonisolated extension Keybindings {
    mutating func read(_ key: String, value: String) -> Bool {
        if key.hasPrefix("bind."), let command = TerminalCommand(rawValue: String(key.dropFirst(5))) {
            if value.isEmpty {
                self[command] = nil
                return true
            }
            guard let parsed = Shortcut.parse(value) else { return false }
            self[command] = parsed
            return true
        }
        guard key.hasPrefix("sequence."),
            let command = TerminalCommand(rawValue: String(key.dropFirst("sequence.".count)))
        else { return false }
        if value.isEmpty { sequences[command] = nil; return true }
        guard let sequence = ShortcutSequence(value) else { return false }
        sequences[command] = sequence
        return true
    }

    func displayText(for command: TerminalCommand) -> String? {
        let single = self[command]?.displayText
        guard let sequence = sequences[command]?.displayText else { return single }
        return single.map { $0 + " · " + sequence } ?? sequence
    }

    var sequenceLines: [String] {
        guard !sequences.isEmpty else { return [] }
        return ["", "# Two-stroke shortcuts. Start with a Command combination."] + TerminalCommand.allCases.compactMap {
            guard let sequence = sequences[$0] else { return nil }
            return "sequence.\($0.rawValue) = \(sequence.text)"
        }
    }
}
