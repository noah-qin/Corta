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
import Metal
import ObjectiveC
import Synchronization

/// Budget ownership: texture leases, decode permits, and the association
/// that ties a lease to its texture's lifetime.
nonisolated extension KittyImageRenderer {
    /// One texture's share of the pane and global budgets, returned when
    /// its last owner — the cache, or Metal past eviction — lets go.
    final class TextureLease {
        let bytes: Int
        let pane: GlobalTextureBudget
        let global: GlobalTextureBudget
        private var retired = false
        /// False when the budget is taken from the texture this one replaces,
        /// at the moment of install, instead of up front.
        private var holdsReservation: Bool
        init(bytes: Int, pane: GlobalTextureBudget, global: GlobalTextureBudget, holdsReservation: Bool = true) {
            self.bytes = bytes
            self.pane = pane
            self.global = global
            self.holdsReservation = holdsReservation
        }
        var hasReservation: Bool { holdsReservation }
        func takeReservation() { holdsReservation = true }
        /// The budget was moved to the replacement. Deinit must not release it
        /// again. The notification is what a retiring lease used to post, so
        /// other panes still notice the budget moved.
        func surrenderReservation() {
            holdsReservation = false
            NotificationCenter.default.post(name: KittyImageRenderer.decodeFinished, object: nil)
        }
        func retire() {
            guard holdsReservation, !retired else { return }
            retired = true
            pane.markRetired(bytes)
            global.markRetired(bytes)
        }
        deinit {
            guard holdsReservation else { return }
            pane.release(bytes, retired: retired)
            global.release(bytes, retired: retired)
            NotificationCenter.default.post(name: KittyImageRenderer.decodeFinished, object: nil)
        }
    }

    /// A decode that failed for want of something that may come back.
    struct TransientFailure {
        var generation: UInt64
        var attempts: Int
        var retryAt: TimeInterval
    }

    /// Scheduler abandonment and renderer teardown return admission too.
    /// The permit releases whichever budget admitted it: the app-wide
    /// `decodeBudget`, or the pane's own streaming slot.
    final class DecodePermit: Sendable {
        private let released = Atomic<Bool>(false)
        private let budget: GlobalTextureBudget
        init(budget: GlobalTextureBudget) { self.budget = budget }
        /// `holder` still has work to finish, so the wake is for everyone else:
        /// those waiting on this permit. It wakes itself when it has installed.
        func release(whileWorking holder: KittyImageRenderer? = nil) {
            guard !released.exchange(true, ordering: .acquiringAndReleasing) else { return }
            budget.release(1)
            NotificationCenter.default.post(name: KittyImageRenderer.decodeFinished, object: holder)
        }
        deinit { release() }
    }

    /// A texture is born carrying its lease: MTL4 retains textures past cache
    /// eviction (and a timed-out blit past this call), so whoever holds it
    /// last returns the quota.
    func attach(_ lease: TextureLease, to texture: MTLTexture) {
        objc_setAssociatedObject(
            texture, Unmanaged.passUnretained(Self.textureLeaseKey).toOpaque(), lease,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    static func lease(of texture: MTLTexture) -> TextureLease? {
        objc_getAssociatedObject(texture, Unmanaged.passUnretained(textureLeaseKey).toOpaque()) as? TextureLease
    }
}
