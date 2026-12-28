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

/// Fill in a sparse final segment without guessing which application owns it.
nonisolated enum AndroidPointerSamples {
    static func interpolate(from start: CGPoint, to end: CGPoint, bounds: CGSize, moves: Int,
                            elapsed: TimeInterval) -> [CGPoint] {
        let delta = CGPoint(x: end.x - start.x, y: end.y - start.y)
        guard (0...2).contains(moves), elapsed > 0, elapsed < 0.2,
            hypot(delta.x * bounds.width, delta.y * bounds.height) > 12 else { return [] }
        return [CGPoint(x: start.x + delta.x / 3, y: start.y + delta.y / 3),
                CGPoint(x: start.x + delta.x * 2 / 3, y: start.y + delta.y * 2 / 3), end]
    }
}
