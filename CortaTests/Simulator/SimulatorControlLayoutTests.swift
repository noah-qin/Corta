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

import CoreGraphics
import Foundation
import Testing

@testable import Corta

@MainActor
struct SimulatorControlLayoutTests {
    @Test func rotationAndLongLabelsKeepFullTargets() {
        let button = CortaDesign.Metrics.circularButtonRegular
        #expect(button >= 32)
        let pill = 5 * button + 4 * SimulatorControlLayout.buttonSpacing + 2 * SimulatorControlLayout.inset
        // TerminalTab's effective minimum less the hosting view's leading and trailing insets.
        let minimum = 180 - max(PaneSurfaceView.gap, PaneSurfaceView.margin)
        for orientation in [button, 148, 168] {
            let sizes = [CGSize(width: pill, height: button), CGSize(width: orientation, height: button)]
            for width in [minimum, 252, 512, minimum] {
                let frames = SimulatorControlLayout.frames(for: sizes, width: width)
                #expect(frames.map(\.size) == sizes)
                #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= width })
                #expect(!frames[0].intersects(frames[1]))
                #expect((frames[1].minY > 0) == (pill + 8 + orientation > width))
            }
        }
    }
}
