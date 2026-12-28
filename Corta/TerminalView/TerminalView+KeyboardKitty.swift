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
import CortaTerminal

/// Kitty press/release tracking, focus-loss reset, and disambiguated key
/// encoding split from `TerminalView.swift` and `TerminalView+Keyboard.swift`.
extension TerminalView {
    enum KittyReleaseEncoding: Equatable {
        case functional(NSEvent.SpecialKey)
        case csiU(code: UInt32, includeCapsLock: Bool)
    }

    struct DeliveredKeyPress: Equatable {
        let sessionID: UUID?
        let releaseEncoding: KittyReleaseEncoding
    }

    /// Backward-compatible void wrapper over `onKeyWrite` for standalone tests.
    var onKeyBytes: (([UInt8]) -> Void)? {
        get {
            guard let write = onKeyWrite else { return nil }
            return { _ = write($0) }
        }
        set {
            onKeyWrite = newValue.map { sink in
                { bytes in
                    sink(bytes)
                    return true
                }
            }
        }
    }

    func deliverKeyBytes(_ bytes: [UInt8]) -> Bool {
        onKeyWrite?(bytes) ?? false
    }

    func resetDeliveredKeys() {
        deliveredKeyPresses.removeAll()
    }

    func installFocusObservers(for window: NSWindow) {
        focusObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetDeliveredKeys() }
        })
        focusObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetDeliveredKeys() }
        })
    }

    func removeFocusObservers() {
        for observer in focusObservers { NotificationCenter.default.removeObserver(observer) }
        focusObservers.removeAll()
    }

    static func releaseBytes(
        for encoding: KittyReleaseEncoding, modifiers flags: NSEvent.ModifierFlags
    ) -> [UInt8]? {
        switch encoding {
        case .functional(let special):
            return eventTypedFunctionalBytes(for: special, modifiers: flags, eventType: 3)
        case .csiU(let code, let includeCapsLock):
            let effective = includeCapsLock ? flags : flags.subtracting(.capsLock)
            let modifiers = kittyModifiers(effective)
            return Array("\u{1B}[\(code);\(modifiers):3u".utf8)
        }
    }

    struct DisambiguatedKey {
        let bytes: [UInt8]
        let code: UInt32
        let includeCapsLock: Bool
        let reportsRelease: Bool
    }

    static func disambiguatedKey(
        for event: NSEvent, eventType: Int?, optionAsMeta: Bool
    ) -> DisambiguatedKey? {
        let flags = event.modifierFlags
        guard !flags.contains(.command) else { return nil }
        let modifiers = kittyModifiers(flags.subtracting(.capsLock))
        func encoded(_ code: UInt32) -> [UInt8] {
            if modifiers == 1, eventType == nil || eventType == 1 {
                return Array("\u{1B}[\(code)u".utf8)
            }
            let suffix = eventType.map { ":\($0)" } ?? ""
            return Array("\u{1B}[\(code);\(modifiers)\(suffix)u".utf8)
        }
        if event.keyCode == 53 {
            return DisambiguatedKey(bytes: encoded(27), code: 27, includeCapsLock: false, reportsRelease: true)
        }
        if flags.contains(.option), !flags.contains(.control) {
            switch event.keyCode {
            case 36:
                return DisambiguatedKey(bytes: encoded(13), code: 13, includeCapsLock: false, reportsRelease: true)
            case 48:
                return DisambiguatedKey(bytes: encoded(9), code: 9, includeCapsLock: false, reportsRelease: true)
            case 51:
                guard eventType != 3 else { return nil }
                return DisambiguatedKey(bytes: encoded(127), code: 127, includeCapsLock: false, reportsRelease: false)
            default: break
            }
            if optionAsMeta, !isTerminalKey(event),
                let base = event.characters(byApplyingModifiers: [])?.lowercased().unicodeScalars.first,
                (0x20...0x7E).contains(base.value)
            {
                return DisambiguatedKey(
                    bytes: encoded(base.value), code: base.value, includeCapsLock: false, reportsRelease: true)
            }
        }
        guard flags.contains(.control),
            let characters = event.charactersIgnoringModifiers?.lowercased(),
            let scalar = characters.unicodeScalars.first
        else { return nil }
        let ambiguous: Set<UInt32> = [
            UInt32(UnicodeScalar("i").value),
            UInt32(UnicodeScalar("m").value),
            UInt32(UnicodeScalar("h").value),
            UInt32(UnicodeScalar("[").value),
        ]
        guard ambiguous.contains(scalar.value) else { return nil }
        let lockedModifiers = kittyModifiers(flags)
        let suffix = eventType.map { ":\($0)" } ?? ""
        return DisambiguatedKey(
            bytes: Array("\u{1B}[\(scalar.value);\(lockedModifiers)\(suffix)u".utf8),
            code: scalar.value, includeCapsLock: true, reportsRelease: true)
    }

    static func eventTypedFunctionalBytes(for event: NSEvent, eventType: Int) -> [UInt8]? {
        guard let special = event.specialKey else { return nil }
        return eventTypedFunctionalBytes(for: special, modifiers: event.modifierFlags, eventType: eventType)
    }

    static func eventTypedFunctionalBytes(
        for special: NSEvent.SpecialKey, modifiers flags: NSEvent.ModifierFlags, eventType: Int
    ) -> [UInt8]? {
        let modifiers = kittyModifiers(flags)
        let parameter = "\(modifiers):\(eventType)"
        switch special {
        case .upArrow: return Array("\u{1B}[1;\(parameter)A".utf8)
        case .downArrow: return Array("\u{1B}[1;\(parameter)B".utf8)
        case .rightArrow: return Array("\u{1B}[1;\(parameter)C".utf8)
        case .leftArrow: return Array("\u{1B}[1;\(parameter)D".utf8)
        case .home: return Array("\u{1B}[1;\(parameter)H".utf8)
        case .end: return Array("\u{1B}[1;\(parameter)F".utf8)
        case .deleteForward: return Array("\u{1B}[3;\(parameter)~".utf8)
        case .insert: return Array("\u{1B}[2;\(parameter)~".utf8)
        case .pageUp: return Array("\u{1B}[5;\(parameter)~".utf8)
        case .pageDown: return Array("\u{1B}[6;\(parameter)~".utf8)
        case .f1: return Array("\u{1B}[1;\(parameter)P".utf8)
        case .f2: return Array("\u{1B}[1;\(parameter)Q".utf8)
        case .f3: return Array("\u{1B}[1;\(parameter)R".utf8)
        case .f4: return Array("\u{1B}[1;\(parameter)S".utf8)
        case .f5: return Array("\u{1B}[15;\(parameter)~".utf8)
        case .f6: return Array("\u{1B}[17;\(parameter)~".utf8)
        case .f7: return Array("\u{1B}[18;\(parameter)~".utf8)
        case .f8: return Array("\u{1B}[19;\(parameter)~".utf8)
        case .f9: return Array("\u{1B}[20;\(parameter)~".utf8)
        case .f10: return Array("\u{1B}[21;\(parameter)~".utf8)
        case .f11: return Array("\u{1B}[23;\(parameter)~".utf8)
        case .f12: return Array("\u{1B}[24;\(parameter)~".utf8)
        default: return nil
        }
    }
}
