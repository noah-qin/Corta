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
import Testing

@testable import Corta

@MainActor
struct SimulatorInspectorReadbackTests {
    @Test(arguments: SimulatorContentSize.allCases)
    func mixedMotionReadbackRecoversWithoutLosingOtherRows(size: SimulatorContentSize) async {
        let target = SimulatorActionTarget(udid: "android:Fixture", platform: "android", epoch: 1,
                                           session: UUID(), androidSerial: "fixture")
        let session = SimulatorInspectorSession()
        let scale = AndroidEmulatorManager.contentSizeFontScales[size]
        let font = scale.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
        func refresh(_ window: Int) async {
            await session.load(target, isCurrent: { true }, read: { publish in
                await SimulatorInspectorField.readAll(publish: publish) { field in
                    let text: String = switch field {
                    case .appearance: "Night mode: yes"
                    case .contrast: "1"
                    case .contentSize: font
                    case .motion:
                        "animator_duration_scale=5\ntransition_animation_scale=5\nwindow_animation_scale=\(window)"
                    }
                    return AndroidEmulatorManager.inspectorState(field, text: text)
                }
            })?.value
        }

        await refresh(5)
        #expect(session.confirmed.slowAnimations == true)
        await refresh(1)
        #expect(session.needsRead && !session.isLoading)
        #expect(session.confirmed.reduceMotion == nil && session.confirmed.slowAnimations == nil)
        #expect(session.confirmed.contentSize == size && session.confirmed.appearance == .dark)
        #expect(session.confirmed.increaseContrast == true)
        await refresh(5)
        #expect(!session.needsRead && !session.isLoading)
        #expect(session.confirmed.slowAnimations == true && session.confirmed.reduceMotion == false)
        #expect(session.confirmed.contentSize == size)
    }
}
