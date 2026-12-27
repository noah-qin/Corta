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

import Foundation

// Editors share the existing config-file write and rollback path.
extension SettingsModel {
    func setCommandHistoryLimit(_ value: Int) {
        set(
            \.commandHistoryLimit, value, clampedTo: Configuration.commandHistoryLimitRange,
            label: L10n.text("ui.history.commands"))
    }

    private static func hasShortcutConflict(
        _ value: Shortcut, for command: TerminalCommand, in configuration: Configuration
    ) -> Bool {
        AppDelegate.hasFixedMenuShortcut(value)
            || configuration.recallHotKey == value
            || configuration.keybindings.sequences.values.contains { $0.prefix == value }
            || TerminalCommand.allCases.contains { $0 != command && configuration.keybindings[$0] == value }
    }

    func setShortcut(_ value: Shortcut?, for command: TerminalCommand) {
        commit { configuration in
            if let value, Self.hasShortcutConflict(value, for: command, in: configuration) {
                return L10n.text("ui.shortcut.conflict")
            }
            configuration.keybindings[command] = value
            return nil
        }
    }

    func resetShortcut(_ command: TerminalCommand) {
        commit { configuration in
            if let defaultShortcut = command.defaultShortcut,
                Self.hasShortcutConflict(defaultShortcut, for: command, in: configuration)
            {
                return L10n.text("ui.shortcut.conflict")
            }
            configuration.keybindings.reset(command)
            return nil
        }
    }

    enum PresetSaveResult: Equatable {
        case saved, invalid, writeFailed(String)
    }

    func savePreset(_ preset: Preset, replacing originalName: String?) -> PresetSaveResult {
        guard Self.validPresetName(preset.name), preset.isUsable else { return .invalid }
        var duplicate = false
        let saved = commit { configuration in
            guard !configuration.presets.contains(where: { $0.name == preset.name && $0.name != originalName })
            else {
                duplicate = true
                return L10n.text("ui.presets.invalid")
            }
            if let index = configuration.presets.firstIndex(where: { $0.name == originalName }) {
                configuration.presets[index] = preset
            } else {
                configuration.presets.append(preset)
            }
            return nil
        }
        if duplicate { return .invalid }
        return saved ? .saved : .writeFailed(saveStatus.message)
    }

    nonisolated static func validPresetName(_ name: String) -> Bool {
        !name.isEmpty
            && !name.contains(where: {
                $0.isWhitespace || $0 == "." || $0 == "=" || $0 == "#" || $0.isNewline || $0 == "\0"
            })
    }

    func removePreset(_ name: String) {
        commit { $0.presets.removeAll { $0.name == name }; return nil }
    }
}
