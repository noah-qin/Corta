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
    // MARK: - Setters

    func setStatusItem(_ item: SystemMetrics.Item, enabled: Bool) {
        commit { config in
            if enabled { config.statusItems.insert(item) } else { config.statusItems.remove(item) }
            return nil
        }
    }
    func setStatusNetworkInterface(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let (parsed, unknown) = Configuration.parse("status-network-interface = \(name)")
        guard unknown.isEmpty else { return }
        commit { $0.statusNetworkInterface = parsed.statusNetworkInterface; return nil }
    }

    func setInputSourceColor(_ value: String, direct: Bool) {
        commit { configuration in
            guard let normalized = value.isEmpty ? "" : Theme.color(value).map(Theme.hex) else {
                return L10n.text("inputSource.color.invalid")
            }
            if direct {
                configuration.inputSourceDirectColor = normalized
            } else {
                configuration.inputSourceIMEColor = normalized
            }
            return nil
        }
    }

    /// Refused unless the grid can lay the family out, the rule
    /// `TerminalFont.primary` applies: writing one it would not use would
    /// make the file say something the app will not do.
    func setFontFamily(_ value: String) {
        commit { configuration in
            guard value == Configuration.systemFontFamily || MonospacedFontCatalog.isUsable(family: value) else {
                return L10n.text("ui.font.invalid")
            }
            configuration.fontFamily = value
            return nil
        }
    }

    /// Refused unless the family can draw CJK, the rule the cascade applies.
    func setCJKFontFamily(_ value: String) {
        commit { configuration in
            guard value == Configuration.automaticCJKFontFamily || MonospacedFontCatalog.isUsableCJK(family: value)
            else { return L10n.text("ui.font.invalid") }
            configuration.cjkFontFamily = value
            return nil
        }
    }

    func setLineSpacing(_ value: Double) {
        commit { $0.lineSpacing = Configuration.snappedLineSpacing(value); return nil }
    }

    func setFontSize(_ value: Double) {
        set(\.fontSize, value, clampedTo: Configuration.fontSizeRange, label: L10n.text("settings.label.size"))
    }

    func setScrollbackLines(_ value: Int) {
        set(
            \.scrollbackLines, value, clampedTo: Configuration.scrollbackLinesRange,
            label: L10n.text("settings.label.scrollback"))
    }

    func setColumns(_ value: Int) {
        set(\.columns, value, clampedTo: Configuration.columnsRange, label: L10n.text("settings.label.columns"))
    }

    func setRows(_ value: Int) {
        set(\.rows, value, clampedTo: Configuration.rowsRange, label: L10n.text("settings.label.rows"))
    }

    /// Refused rather than written: the page is a front over the config
    /// file, and writing a template that cannot be launched would make the
    /// file say something the app will not do.
    func setOpenFileCommand(_ value: String) {
        commit { configuration in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Configuration.isUsableOpenFileCommand(trimmed) else {
                return L10n.text("settings.status.openFileCommand")
            }
            configuration.openFileCommand = trimmed
            return nil
        }
    }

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
        guard Self.validPresetName(preset.name), preset.isUsable, preset.hasRepresentableValues else {
            return .invalid
        }
        var duplicate = false
        let saved = commitPreset { configuration in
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
