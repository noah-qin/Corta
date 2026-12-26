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

nonisolated extension TerminalImport {
    static func ghostty(_ text: String, palettes: URL? = nil) throws -> Self {
        var result = Self(label: "Ghostty")
        var theme: String?
        let lines = text.split(maxSplits: 4096, whereSeparator: \.isNewline)
        guard lines.count <= 4096 else { throw InvalidSource.unsupported }
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let separator = line.firstIndex(of: "=") else {
                result.skipped.append("#\(index + 1)")
                continue
            }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.first == "\"", value.last == "\"" {
                value = String(value.dropFirst().dropLast())
            }
            if key == "theme" {
                theme = value
            } else if value.utf8.count > 256 || !result.accept(key: key, value: value) {
                result.skipped.append(label(key))
            }
        }
        if let theme { result.applyTheme(theme, palettes: palettes) }
        return result
    }

    /// Resolve at most one name in the application's own palette directory.
    /// No includes, paths, symlinks or user-defined theme directories. Read
    /// only color slots and let explicit config colors win in either order.
    private mutating func applyTheme(_ name: String, palettes: URL?) {
        guard name.utf8.count <= 256 else { skipped.append("theme"); return }
        if let local = Theme.named(name.lowercased()) {
            settings["theme"] = local.name
            return
        }
        guard let palettes, let body = Self.bundledPalette(name, in: palettes) else {
            skipped.append("theme")
            return
        }
        var palette = Self(label: "Ghostty")
        for line in body.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard ["foreground", "background", "cursor-color", "palette"].contains(key) else { continue }
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if value.utf8.count <= 256 { _ = palette.accept(key: key, value: value) }
        }
        if palette.colors.isEmpty { skipped.append("theme") }
        colors.merge(palette.colors) { explicit, _ in explicit }
    }

    private static func bundledPalette(_ name: String, in directory: URL) -> String? {
        let valid = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_+.()"))
        guard directory.isFileURL, !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."),
            name.unicodeScalars.allSatisfy(valid.contains)
        else { return nil }
        let folder = open(directory.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard folder >= 0 else { return nil }
        defer { close(folder) }
        let file = openat(folder, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 65_536,
            let data = try? handle.read(upToCount: 65_537), data.count <= 65_536 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private mutating func accept(key: String, value: String) -> Bool {
        switch key {
        case "font-size": recordSize(value)
        case "font-family": recordFamily(value)
        case "background", "foreground", "cursor-color":
            guard let color = Theme.color(value) else { return false }
            colors[key == "cursor-color" ? "cursor" : key] = Theme.hex(color)
        case "palette":
            let parts = value.components(separatedBy: "=")
            guard parts.count == 2, let number = Int(parts[0]), (0...15).contains(number),
                let color = Theme.color(parts[1])
            else { return false }
            colors["ansi\(number)"] = Theme.hex(color)
        case "cursor-style":
            guard let shape = Configuration.CursorShape(rawValue: value) else { return false }
            settings["cursor-shape"] = shape.rawValue
        case "cursor-style-blink":
            guard let flag = Bool(value) else { return false }
            settings["cursor-blink"] = String(flag)
        case "copy-on-select":
            // On macOS Ghostty's true/primary targets an app-private
            // selection buffer. Never promote that to a system copy.
            switch value {
            case "none", "false", "true", "primary": settings["copy-on-select"] = "false"
            case "clipboard", "both": settings["copy-on-select"] = "true"
            default: return false
            }
            if ["true", "primary", "both"].contains(value) { skipped.append("copy-on-select · primary") }
        case "macos-option-as-alt":
            guard ["true", "false", "left", "right"].contains(value) else { return false }
            settings["left-option"] = ["true", "left"].contains(value) ? "meta" : "text"
            settings["right-option"] = ["true", "right"].contains(value) ? "meta" : "text"
        case "keybind": return bind(value)
        default: return false
        }
        return true
    }

    private mutating func bind(_ value: String) -> Bool {
        let parts = value.components(separatedBy: "=")
        guard parts.count == 2, let action = Self.ghosttyActions[parts[1]] else { return false }
        let stroke = parts[0].components(separatedBy: "+").map { $0 == "super" ? "cmd" : $0 }.joined(separator: "+")
        guard let key = Shortcut.parse(stroke) else { return false }
        recordShortcut(key, for: action)
        return true
    }

    private static let ghosttyActions: [String: TerminalCommand] = [
        "new_tab": .newTab, "new_window": .newWindow, "previous_tab": .previousTab, "next_tab": .nextTab,
        "new_split:right": .splitRight, "new_split:down": .splitDown, "goto_split:left": .focusLeft,
        "goto_split:right": .focusRight, "goto_split:top": .focusUp, "goto_split:bottom": .focusDown,
        "toggle_split_zoom": .zoomPane, "equalize_splits": .equalizePanes,
        "copy_to_clipboard": .copy, "paste_from_clipboard": .paste, "select_all": .selectAll,
        "scroll_to_top": .scrollToTop, "scroll_to_bottom": .scrollToBottom,
        "scroll_page_up": .scrollPageUp, "scroll_page_down": .scrollPageDown,
        "reset_font_size": .resetFontSize, "increase_font_size:1": .increaseFontSize,
        "decrease_font_size:1": .decreaseFontSize,
    ]
}
