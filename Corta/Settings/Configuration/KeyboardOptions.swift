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

nonisolated extension Configuration {
    enum OptionBehavior: String, CaseIterable, Sendable {
        case inherit, meta, text

        func sendsMeta(default legacy: Bool) -> Bool {
            switch self {
            case .inherit: legacy
            case .meta: true
            case .text: false
            }
        }
    }

    /// AppKit preserves the low device-dependent bits from IOLLEvent.h
    /// (NX_DEVICELALTKEYMASK and NX_DEVICERALTKEYMASK). Synthetic events
    /// without a side continue to use the user's original preference.
    func sendsMeta(_ flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.option) else { return false }
        switch flags.rawValue & 0x60 {
        case 0x20: return leftOption.sendsMeta(default: optionAsMeta)
        case 0x40: return rightOption.sendsMeta(default: optionAsMeta)
        case 0x60:
            return leftOption.sendsMeta(default: optionAsMeta) || rightOption.sendsMeta(default: optionAsMeta)
        default: return optionAsMeta
        }
    }
}

nonisolated extension ConfigurationKey {
    static let recallHotKey = Self(name: "recall-hotkey", read: { configuration, value in
        if value.isEmpty || value == "off" {
            configuration.recallHotKey = nil
            return true
        }
        guard let key = Shortcut.parse(value), RecallHotKey.isRegistrable(key) else { return false }
        configuration.recallHotKey = key
        return true
    }, write: { $0.recallHotKey?.text ?? "off" })
}
