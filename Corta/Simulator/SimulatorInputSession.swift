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
import Synchronization

/// One FIFO per attached display session. Cancellation fences queued moves
/// and releases a held finger using the original panel, even after a fold.
nonisolated final class SimulatorInputSession: @unchecked Sendable {
    let queue = DispatchQueue(label: "dev.noahqin.Corta.simulator.contact", qos: .userInteractive)
    private let cancelled = Mutex(false)
    var isCancelled: Bool { cancelled.withLock { $0 } }
    var lastBeganUptime: UInt64 = 0
    var lastMovedUptime: UInt64 = 0
    struct Contact {
        let id: String
        let panel: SimulatorIntegratedPanel
        let point: CGPoint
    }
    var held: Contact?

    func cancel() {
        cancelled.withLock { $0 = true }
        queue.async { self.lift() }
    }

    func lift() {
        guard let contact = held else { return }
        held = nil
        try? SimulatorHIDBridge.shared.sendTouch(
            udid: contact.id, normalizedPoint: contact.point, phase: .ended, panel: contact.panel)
    }
}
