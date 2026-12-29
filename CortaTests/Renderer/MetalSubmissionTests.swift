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
import Synchronization
import Testing

@testable import Corta

/// Submission failures need no Metal device or drawable.
struct MetalSubmissionTests {
    @Test func onlyAnUnstagedLaunchOrExplicitArchiveTestUsesDisk() {
        let stage = URL(fileURLWithPath: "/tmp/test-stage", isDirectory: true)
        #expect(!QuadPipelineCache.usesDiskArchive(stageDirectory: stage, exerciseArchive: false))
        #expect(QuadPipelineCache.usesDiskArchive(stageDirectory: stage, exerciseArchive: true))
        #expect(QuadPipelineCache.usesDiskArchive(stageDirectory: nil, exerciseArchive: false))
        #expect(QuadPipelineCache.usesDiskArchive(stageDirectory: nil, exerciseArchive: true))
    }

    @Test func rejectedRenderReleasesOnlyItsSlotWithoutCompletingOlderWork() {
        let feedback = Metal4Backend.FrameCompletion()
        let slot = DispatchSemaphore(value: 0)
        feedback.note(1)
        // Frame 2 is in flight when the next encoder fails to open.
        feedback.rejectRender(slot: slot)
        let needsRecovery = feedback.failed.load(ordering: .acquiring)
        #expect(needsRecovery)
        #expect(feedback.completed == 1)
        #expect(slot.wait(timeout: .now()) == .success)
        #expect(slot.wait(timeout: .now()) == .timedOut)
        feedback.note(2)
        #expect(feedback.completed == 2)
    }

    @Test func rejectedFirstRenderDoesNotProveARebuiltQueue() {
        let feedback = Metal4Backend.FrameCompletion()
        feedback.rejectRender(slot: DispatchSemaphore(value: 0))
        #expect(feedback.completed == 0)
    }

    @Test func missingBlitNeverPublishesAnUnsignalledWait() {
        var frame: UInt64 = 7
        var waits: [UInt64] = []
        for _ in 0..<2 {
            let missing: Int? = Metal4Backend.beginCopy(frame: &frame) { value in
                waits.append(value)
                return nil
            }
            #expect(missing == nil)
            #expect(frame == 7)
        }
        let encoder: Int? = Metal4Backend.beginCopy(frame: &frame) { value in
            waits.append(value)
            return 42
        }
        #expect(encoder == 42)
        #expect(frame == 8)
        #expect(waits == [8, 8, 8])
    }

    @Test func missingCopyBufferAlsoRequestsRedraw() {
        let rejected = Mutex(false)
        let drawn = Metal4Backend.rejectCopy(.commandBufferUnavailable, drawable: nil) { error in
            if case Metal4BackendError.commandBufferUnavailable? = error {
                rejected.withLock { $0 = true }
            }
        }
        #expect(!drawn)
        let receivedError = rejected.withLock { $0 }
        #expect(receivedError)
    }

    @Test(arguments: [false, true])
    func failedCopyDropsTheFrameAndWaitsForRenderFeedback(renderFirst: Bool) {
        let results = Mutex<[Bool]>([])
        let join = FrameCompletionJoin { error in
            let rejected: Bool
            if case Metal4BackendError.commandEncoderUnavailable? = error {
                rejected = true
            } else {
                rejected = false
            }
            results.withLock { $0.append(rejected) }
        }
        if renderFirst { join.complete(nil) }
        #expect(results.withLock { $0 }.isEmpty)
        let drawn = Metal4Backend.rejectCopy(.commandEncoderUnavailable, drawable: nil) { error in
            join.complete(error)
        }
        #expect(!drawn)
        if !renderFirst {
            #expect(results.withLock { $0 }.isEmpty)
            join.complete(nil)
        }
        #expect(results.withLock { $0 } == [true])
    }
}
