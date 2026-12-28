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

/// Terminal column-width calculation used to verify aligned CLI tables.
public enum CortaCLITableLayout {
    public static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { $0 + characterDisplayWidth($1) }
    }

    public static func pad(_ text: String, to targetWidth: Int) -> String {
        let current = displayWidth(text)
        guard current < targetWidth else { return text }
        return text + String(repeating: " ", count: targetWidth - current)
    }

    public static func truncate(_ text: String, maxWidth: Int) -> String {
        guard displayWidth(text) > maxWidth else { return text }
        var result = ""
        var width = 0
        for char in text {
            let columns = characterDisplayWidth(char)
            if width + columns > maxWidth - 1 { break }
            result.append(char)
            width += columns
        }
        return result + "…"
    }

    private static func characterDisplayWidth(_ char: Character) -> Int {
        guard let first = char.unicodeScalars.first else { return 0 }
        let scalars = char.unicodeScalars
        if scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x200D }) { return 2 }
        let scalar = first.value
        if scalar == 0 || (0x0300...0x036F).contains(scalar) || (0xFE00...0xFE0F).contains(scalar)
            || (0x200B...0x200F).contains(scalar) || (0x202A...0x202E).contains(scalar)
        {
            return 0
        }
        if (0x1100...0x115F).contains(scalar)
            || (0x2E80...0x303E).contains(scalar)
            || (0x3040...0x33FF).contains(scalar)
            || (0x3400...0x4DBF).contains(scalar)
            || (0x4E00...0x9FFF).contains(scalar)
            || (0xA000...0xA4CF).contains(scalar)
            || (0xAC00...0xD7A3).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar)
            || (0xFE10...0xFE19).contains(scalar)
            || (0xFE30...0xFE6F).contains(scalar)
            || (0xFF00...0xFF60).contains(scalar)
            || (0xFFE0...0xFFE6).contains(scalar)
            || (0x1F300...0x1FAFF).contains(scalar)
            || (0x20000...0x3FFFD).contains(scalar)
        {
            return 2
        }
        return 1
    }
}
