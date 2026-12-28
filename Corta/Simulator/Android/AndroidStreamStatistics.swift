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

/// Sequence gaps at the emulator source. A gap is independent of GPU presentation.
nonisolated struct AndroidStreamStatistics: Sendable {
    private var generation: Int?
    private(set) var sequence: UInt64?
    private(set) var timestampUs: UInt64 = 0
    private(set) var skipped: UInt64 = 0
    private(set) var received: UInt64 = 0

    mutating func record(_ frame: AndroidEmulatorMessages.Frame, generation: Int) {
        let current = frame.sequence
        if self.generation == generation, let previous = sequence {
            // Emulator 37 publishes uint32. Preserve its wrap while allowing
            // wider counters from a future producer.
            let delta = current < previous && previous <= UInt32.max
                ? UInt64(UInt32(truncatingIfNeeded: current) &- UInt32(previous)) : current &- previous
            if delta > 1, delta < UInt32.max / 2 { skipped &+= delta - 1 }
        }
        self.generation = generation
        received &+= 1
        sequence = current
        timestampUs = frame.timestampUs
    }
}
