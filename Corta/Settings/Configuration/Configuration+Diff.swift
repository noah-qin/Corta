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

nonisolated extension Configuration {
    /// Canonical per-field map used to distinguish non-conflicting external
    /// edits from conflicting edits to the same key during concurrent saves.
    func fieldMap() -> [String: String] {
        var map: [String: String] = [:]
        for (_, keys) in Self.scalarSections {
            for key in keys { map["scalar.\(key.name)"] = key.write(self) }
        }
        for preset in presets {
            map["preset.\(preset.name)"] = preset.serializedLines.joined(separator: "\n")
        }
        for theme in customThemes {
            map["theme.\(theme.name)"] = serializedThemeLines(theme)
        }
        for (command, shortcut) in keybindings.overriddenCommands {
            map["bind.\(command.rawValue)"] = shortcut?.text ?? ""
        }
        for (command, sequence) in keybindings.sequences {
            map["sequence.\(command.rawValue)"] = sequence.text
        }
        return map
    }

    private func serializedThemeLines(_ theme: Theme) -> String {
        var lines = ["theme.\(theme.name).name = \(theme.displayName)"]
        for (label, variant) in [("dark", theme.dark), ("light", theme.light)] {
            let prefix = "theme.\(theme.name).\(label)"
            lines.append("\(prefix).foreground = \(Theme.hex(variant.foreground))")
            lines.append("\(prefix).background = \(Theme.hex(variant.background))")
            lines.append("\(prefix).cursor = \(Theme.hex(variant.cursor))")
            lines.append("\(prefix).ansi = \(variant.ansi.map(Theme.hex).joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }

    /// Keys changed both externally (`disk != base`) and locally
    /// (`pending != base`) to different values.
    static func conflictingKeys(
        base: Configuration, disk: Configuration, pending: Configuration
    ) -> Set<String> {
        let baseMap = base.fieldMap()
        let diskMap = disk.fieldMap()
        let pendingMap = pending.fieldMap()
        var conflicts = Set<String>()
        for key in Set(baseMap.keys).union(diskMap.keys).union(pendingMap.keys) {
            let baseValue = baseMap[key]
            let diskValue = diskMap[key]
            let pendingValue = pendingMap[key]
            if diskValue != baseValue, pendingValue != baseValue, diskValue != pendingValue {
                conflicts.insert(key)
            }
        }
        return conflicts
    }
}
