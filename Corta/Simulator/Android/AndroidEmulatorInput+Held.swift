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

nonisolated extension AndroidEmulatorInput {
    /// The emulator shares input slots across streams and does not lift
    /// contacts on disconnect. Retain only the corresponding release events.
    struct HeldInput {
        private var touch: Event?
        private var mouse: Event?
        private var keys: [String] = []

        var isEmpty: Bool { touch == nil && mouse == nil && keys.isEmpty }

        var releaseEvents: [Event] {
            [touch, mouse].compactMap { $0 } + keys.reversed().map { Event.key($0, .up) }
        }

        var releases: [[UInt8]] { releaseEvents.compactMap(\.streamPayload) }

        mutating func record(_ event: Event) {
            switch event {
            case .touch(let x, let y, let pressed, _):
                touch = pressed ? .touch(x: x, y: y, pressed: false, isDrag: false) : nil
            case .contacts(_, let release):
                touch = release.map { .contacts($0) }
            case .mouse(let x, let y, let buttons):
                mouse = buttons == 0 ? nil : .mouse(x: x, y: y, buttons: 0)
            case .key(let key, .down):
                if !keys.contains(key) { keys.append(key) }
            case .key(let key, .up):
                keys.removeAll { $0 == key }
            case .key(_, .press), .clipboard, .text, .wheel:
                break
            }
        }
    }
}
