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

nonisolated extension TerminalRenderer {
    /// Keep all address-bound resources alive while closing queues drain. A
    /// pane may have several hung queues, which share one background deadline.
    func retireAfterDetaching() {
        DispatchQueue.global(qos: .utility).async { [self] in
            let queues = withExclusiveAccess {
                isRetiring = true
                return [backend, captureBackend].compactMap { $0 } + retiredBackends
            }
            let deadline = DispatchTime.now() + .seconds(1)
            var stuck: [Metal4Backend] = []
            withExtendedLifetime(self) {
                for queue in queues where !queue.drainForRetirement(until: deadline) {
                    stuck.append(queue)
                }
            }
            // Dropping `self` frees a backend whose wait timed out. Keep those
            // until the GPU signals, instead of releasing them under a stuck
            // command buffer (`Invalid Resource`).
            if !stuck.isEmpty { MetalBackendGraveyard.adopt(stuck) }
        }
    }

    func trimIdleGlyphs() {
        withExclusiveAccess {
            guard captureBackend?.hasFramesInFlight != true else { return }
            guard glyphAtlas.trimIdlePages() else { return }
            backend.dropRetired(through: backend.completedFrameCount)
            captureBackend?.dropRetired(through: captureBackend?.completedFrameCount ?? 0)
            retiredBackends.removeAll { !$0.hasFramesInFlight }
            invalidate()
        }
    }
}

/// Backends whose retirement wait timed out. Held until every in-flight
/// frame completes, then released. Freeing them at the timeout is an
/// `Invalid Resource` fault if the GPU is still reading the bindings.
///
/// `nonisolated`: the app's default isolation is the main actor, and
/// `retireAfterDetaching` calls `adopt` from a background queue.
nonisolated enum MetalBackendGraveyard: Sendable {
    private nonisolated(unsafe) static let lock = NSLock()
    private nonisolated(unsafe) static var held: [Metal4Backend] = []
    private nonisolated(unsafe) static let queue = DispatchQueue(
        label: "dev.noahqin.Corta.metal-graveyard", qos: .utility, attributes: .concurrent)

    static func adopt(_ backends: [Metal4Backend]) {
        let pending = backends.filter { !$0.drainedForRetirement }
        guard !pending.isEmpty else { return }
        lock.lock()
        held.append(contentsOf: pending)
        lock.unlock()
        for backend in pending {
            queue.async {
                backend.finishRetirementWhenIdle()
                lock.lock()
                held.removeAll { $0 === backend }
                lock.unlock()
            }
        }
    }
}
