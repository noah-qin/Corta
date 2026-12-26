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

/// The source is data only. No command, profile identifier, included file,
/// environment variable or raw config line can flow into the Corta file.
nonisolated struct TerminalImport: Sendable {
    let label: String
    var settings: [String: String] = [:]
    var colors: [String: String] = [:]
    var shortcuts: [TerminalCommand: Shortcut] = [:]
    var skipped: [String] = []
    var conflicts: [String] = []

    enum InvalidSource: Error { case unsupported }

    static func load(_ url: URL, ghosttyPalettes: URL? = nil) throws -> [Self] {
        guard url.isFileURL else { throw InvalidSource.unsupported }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw InvalidSource.unsupported }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        let limit = ConfigurationStore.maximumFileBytes
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
            let data = try handle.read(upToCount: limit + 1)
        else { throw InvalidSource.unsupported }
        return try parse(data, ghosttyPalettes: ghosttyPalettes)
    }

    static func parse(_ data: Data, ghosttyPalettes: URL? = nil) throws -> [Self] {
        guard !data.isEmpty, data.count <= ConfigurationStore.maximumFileBytes else {
            throw InvalidSource.unsupported
        }
        let start = data.drop(while: { [9, 10, 13, 32].contains($0) })
        if start.first == 123 || start.first == 91 {
            return try profiles(JSONSerialization.jsonObject(with: data))
        }
        if start.first == 60 || start.starts(with: "bplist".utf8) {
            return try profiles(PropertyListSerialization.propertyList(from: data, format: nil))
        }
        guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else {
            throw InvalidSource.unsupported
        }
        return [try ghostty(text, palettes: ghosttyPalettes)]
    }

    /// Keep control characters, direction overrides and arbitrary values
    /// out of the headings and the list of skipped keys.
    static func label(_ key: String) -> String {
        let safe = key.unicodeScalars.prefix(48).filter {
            CharacterSet.alphanumerics.contains($0) || " -_.".unicodeScalars.contains($0)
        }
        return safe.isEmpty ? "?" : String(String.UnicodeScalarView(safe))
    }

    mutating func recordSize(_ value: String) {
        guard let size = Double(value), Configuration.fontSizeRange.contains(size) else {
            skipped.append("font-size")
            return
        }
        settings["font-size"] = String(Int(size.rounded()))
    }

    mutating func recordFamily(_ value: String) {
        guard settings["font-family"] == nil, !value.isEmpty, value.utf8.count <= 128 else {
            skipped.append("font-family")
            return
        }
        let face = CTFontCreateWithName(value as CFString, 12, nil)
        let name = CTFontCopyPostScriptName(face) as String
        let family = name == value ? CTFontCopyFamilyName(face) as String : value
        guard family.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
            !family.contains("#"), !family.contains("="), MonospacedFontCatalog.isUsable(family: family)
        else {
            skipped.append("font-family")
            return
        }
        settings["font-family"] = family
    }

    mutating func recordShortcut(_ key: Shortcut, for command: TerminalCommand) {
        guard key.modifiers.contains(.command), RecallHotKey.isRegistrable(key) else {
            skipped.append("bind." + command.rawValue)
            return
        }
        if let existing = shortcuts[command], existing != key {
            conflicts.append("bind.\(command.rawValue) = \(key.text)")
            return
        }
        shortcuts[command] = key
    }
}

nonisolated extension TerminalImport {
    struct Preview {
        fileprivate(set) var changes: [String] = []
        fileprivate(set) var conflicts: [String]
        let skipped: [String]

        var displayText: String {
            [
                (L10n.text("migration.supported"), changes),
                (L10n.text("migration.conflicts"), conflicts),
                (L10n.text("migration.skipped"), skipped),
            ].map { title, entries in
                (["\(title) (\(entries.count))"] + entries).joined(separator: "\n")
            }.joined(separator: "\n\n")
        }
    }

    /// Resolve against one immutable snapshot. A conflict never silently
    /// unbinds another action, a customized shortcut or a two-stroke prefix.
    func preview(in config: Configuration, reserved: (Shortcut) -> Bool = { _ in false }) -> Preview {
        var result = Preview(conflicts: conflicts, skipped: skipped)
        var mapped = settings
        if !colors.isEmpty {
            let name = themeName(in: config)
            if let base = mapped["theme"] { mapped["theme.\(name).inherit"] = base }
            mapped["theme"] = name
            for (key, value) in colors {
                for mode in ["dark", "light"] { mapped["theme.\(name).\(mode).\(key)"] = value }
            }
        }
        result.changes = mapped.map { "\($0.key) = \($0.value)" }.sorted()
        var bindings = config.keybindings
        for command in TerminalCommand.allCases {
            guard let shortcut = shortcuts[command] else { continue }
            let line = "bind.\(command.rawValue) = \(shortcut.text)"
            if bindings[command] != shortcut && bindings[command] != command.defaultShortcut
                || shortcut == config.recallHotKey || reserved(shortcut)
                || bindings.sequences.values.contains(where: { $0.prefix == shortcut })
                || TerminalCommand.allCases.contains(where: { $0 != command && bindings[$0] == shortcut }) {
                result.conflicts.append(line)
            } else {
                result.changes.append(line)
                bindings[command] = shortcut
            }
        }
        return result
    }

    private func themeName(in config: Configuration) -> String {
        let base = label == "Ghostty" ? "imported-ghostty" : "imported-iterm2"
        var name = base
        var index = 1
        while Theme.named(name, in: config) != nil {
            index += 1
            name = "\(base)-\(index)"
        }
        return name
    }
}
