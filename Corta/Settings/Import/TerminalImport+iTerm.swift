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

nonisolated extension TerminalImport {
    private typealias Profile = [String: Any]

    /// Accept an exported profile, an .itermcolors file, Dynamic Profiles,
    /// or the preferences plist. Read plain dictionaries only, never archives.
    static func profiles(_ object: Any) throws -> [Self] {
        let root = object as? Profile ?? [:]
        let raw = root["Profiles"] ?? root["New Bookmarks"] ?? object
        if let single = raw as? Profile, !single.isEmpty {
            return [try profile(single, globals: [:])]
        }
        guard var list = raw as? [Profile], (1...64).contains(list.count) else { throw InvalidSource.unsupported }
        if let preferred = root["Default Bookmark Guid"] as? String,
            let index = list.firstIndex(where: { $0["Guid"] as? String == preferred }) {
            list.insert(list.remove(at: index), at: 0)
        }
        let globals = root.filter { ["CopySelection", "GlobalKeyMap"].contains($0.key) }
        return try list.map { try profile($0, globals: globals) }
    }

    private static func profile(_ fields: Profile, globals: Profile) throws -> Self {
        guard fields.count <= 4096 else { throw InvalidSource.unsupported }
        let suffix = (fields["Name"] as? String).map { " · " + label($0) } ?? ""
        var result = Self(label: "iTerm2" + suffix)
        let all = fields.merging(globals) { local, _ in local }
        for key in all.keys.sorted() {
            guard let value = all[key] else { continue }
            if !result.acceptITerm(key: key, value: value) { result.skipped.append(label(key)) }
        }
        return result
    }

    private mutating func acceptITerm(key: String, value: Any) -> Bool {
        switch key {
        case "Name", "Guid": break
        case "Normal Font":
            guard let font = value as? String, let space = font.lastIndex(of: " ") else { return false }
            recordFamily(String(font[..<space]))
            recordSize(String(font[font.index(after: space)...]))
        case "Option Key Sends", "Right Option Key Sends":
            // iTerm2's value 1 sends an 8-bit Meta byte, not an Escape prefix.
            guard let option = value as? Int, option == 0 || option == 2 else { return false }
            settings[key == "Option Key Sends" ? "left-option" : "right-option"] = option == 2 ? "meta" : "text"
        case "CopySelection", "Blinking Cursor":
            guard let flag = value as? Bool else { return false }
            settings[key == "CopySelection" ? "copy-on-select" : "cursor-blink"] = String(flag)
        case "Cursor Type":
            guard let number = value as? Int, let shape = [0: "underline", 1: "bar", 2: "block"][number]
            else { return false }
            settings["cursor-shape"] = shape
        case "Keyboard Map", "GlobalKeyMap":
            guard let map = value as? Profile, map.count <= 512 else { return false }
            for (index, stroke) in map.keys.sorted().enumerated()
            where !bindITerm(stroke, item: map[stroke] as? Profile) {
                skipped.append("\(key) #\(index + 1)")
            }
        default:
            guard let field = Self.colorFields[key], let components = value as? Profile,
                let color = Self.hex(components) else { return false }
            colors[field] = color
        }
        return true
    }

    private static let colorFields: [String: String] = {
        var fields = ["Foreground Color": "foreground", "Background Color": "background", "Cursor Color": "cursor"]
        for number in 0...15 { fields["Ansi \(number) Color"] = "ansi\(number)" }
        return fields
    }()

    private static func hex(_ components: Profile) -> String? {
        func channel(_ name: String) -> Float? {
            guard let value = components[name + " Component"] as? NSNumber,
                CFGetTypeID(value) != CFBooleanGetTypeID(), (0...1).contains(value.doubleValue)
            else { return nil }
            return value.floatValue
        }
        guard let red = channel("Red"), let green = channel("Green"), let blue = channel("Blue") else {
            return nil
        }
        return Theme.hex(SIMD4(red, green, blue, 1))
    }

    private static let iTermActions: [Int: TerminalCommand] = [
        0: .nextTab, 2: .previousTab, 4: .scrollToBottom, 5: .scrollToTop, 8: .scrollPageDown,
        9: .scrollPageUp, 18: .focusLeft, 19: .focusRight, 20: .focusUp, 21: .focusDown,
    ]

    private mutating func bindITerm(_ stroke: String, item: Profile?) -> Bool {
        let parts = stroke.components(separatedBy: "-")
        guard parts.count == 2, parts.allSatisfy({ $0.hasPrefix("0x") }),
            let scalar = UInt32(parts[0].dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init),
            let mask = UInt(parts[1].dropFirst(2), radix: 16),
            let number = item?["Action"] as? Int, let action = Self.iTermActions[number]
        else { return false }
        let flags = NSEvent.ModifierFlags(rawValue: mask)
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        guard flags.subtracting(modifiers.union(.numericPad)).isEmpty else { return false }
        recordShortcut(Shortcut(String(scalar).lowercased(), flags.intersection(modifiers)), for: action)
        return true
    }
}
