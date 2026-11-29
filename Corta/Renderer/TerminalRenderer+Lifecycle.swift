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
            withExtendedLifetime(self) {
                for queue in queues { queue.drainForRetirement(until: deadline) }
            }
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
