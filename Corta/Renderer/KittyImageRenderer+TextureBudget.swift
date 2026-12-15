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

import CortaTerminal
import Metal

nonisolated extension KittyImageRenderer {
    /// Whether this pane can hold `bytes` once `pendingRelease` returns.
    /// The shared budget is not a reason to drop this pane's own textures:
    /// that room comes back when another pane releases, and the block retries.
    /// Caller holds `lock`.
    private func paneReplacementFitsLocked(
        id: KittyGraphics.ImageID, bytes: Int, pendingRelease: Int, keepsCurrent: Bool
    ) -> Bool {
        let pane = paneBudget.reservedBytes - pendingRelease
        if pane + bytes <= textureByteBudget { return true }
        guard keepsCurrent else { return false }
        let oldBytes = textureBytes[id] ?? 0
        return pane - oldBytes + bytes <= textureByteBudget
    }

    /// Whether `bytes` fit once `pendingRelease` of retired reservations return.
    /// The frame on screen can also give up its own reservation. Caller holds `lock`.
    private func replacementFitsLocked(
        id: KittyGraphics.ImageID, bytes: Int, pendingRelease: Int, keepsCurrent: Bool
    ) -> Bool {
        let pane = paneBudget.reservedBytes - pendingRelease
        let global = globalBudget.reservedBytes - pendingRelease
        if pane + bytes <= textureByteBudget, global + bytes <= globalBudget.limit { return true }
        guard keepsCurrent else { return false }
        let oldBytes = textureBytes[id] ?? 0
        return pane - oldBytes + bytes <= textureByteBudget
            && global - oldBytes + bytes <= globalBudget.limit
    }

    /// Reserves admission; caller holds `lock`. GPU work happens after unlocking.
    func reserveLocked(
        id: KittyGraphics.ImageID, generation: UInt64, decoded: DecodedImage?
    ) -> TextureLease? {
        guard let decoded else {
            failedGenerations[id] = generation
            return nil
        }
        let bytes = decoded.width * decoded.height * 4
        knownDecodedBytes[id] = (generation, bytes)
        // Over the whole pane budget: fail permanently rather than evict
        // everything every frame.
        guard bytes <= textureByteBudget else {
            failedGenerations[id] = generation
            return nil
        }
        let keepsCurrent = textures[id] != nil
        let fitsBesideNow = paneBudget.reservedBytes + bytes <= textureByteBudget
            && globalBudget.reservedBytes + bytes <= globalBudget.limit
        // Both fit: reserve the new bytes below, so the room cannot be taken
        // during the upload. They don't, but swapping this frame's own
        // reservation does: keep every other texture and move the budget at
        // install. Evicting here cannot help that swap, and a texture the GPU
        // still holds would not return its bytes anyway.
        if keepsCurrent, !fitsBesideNow {
            let oldBytes = textureBytes[id] ?? 0
            let paneAfterSwap = paneBudget.reservedBytes - oldBytes + bytes
            let globalAfterSwap = globalBudget.reservedBytes - oldBytes + bytes
            if paneAfterSwap <= textureByteBudget, globalAfterSwap <= globalBudget.limit {
                return TextureLease(
                    bytes: bytes, pane: paneBudget, global: globalBudget, holdsReservation: false)
            }
        }
        evictHiddenTexturesLocked(id: id, bytes: bytes, keepsCurrent: keepsCurrent)
        let fitsBeside = !keepsCurrent
            || (paneBudget.reservedBytes + bytes <= textureByteBudget
                && globalBudget.reservedBytes + bytes <= globalBudget.limit)
        // Both fit on the bytes reserved now: charge the new texture and leave
        // the old one up until install. A swap of this frame fits the same way
        // and moves its budget at install. Room that only appears once a
        // retired texture deinits waits; uploading now would fail the swap.
        if keepsCurrent, !fitsBeside,
            replacementFitsLocked(id: id, bytes: bytes, pendingRelease: 0, keepsCurrent: true)
        {
            return TextureLease(bytes: bytes, pane: paneBudget, global: globalBudget, holdsReservation: false)
        }
        guard replacementFitsLocked(id: id, bytes: bytes, pendingRelease: 0, keepsCurrent: false) else {
            budgetBlocked[id] = budgetBlockLocked(generation)
            return nil
        }
        guard paneBudget.tryReserve(bytes) else {
            budgetBlocked[id] = budgetBlockLocked(generation)
            return nil
        }
        guard globalBudget.tryReserve(bytes) else {
            paneBudget.release(bytes)
            // The global budget is transient: retry when its generation moves.
            budgetBlocked[id] = budgetBlockLocked(generation)
            return nil
        }
        // The shared mapping is not charged here: it is released once its
        // pixels are copied to the private texture these bytes account for.
        return TextureLease(bytes: bytes, pane: paneBudget, global: globalBudget)
    }

    private func evictHiddenTexturesLocked(id: KittyGraphics.ImageID, bytes: Int, keepsCurrent: Bool) {
        // Hidden textures, oldest first. One this cache owns alone frees its
        // reservation now. One the GPU still holds is left in place so a later
        // freeable texture is still reached.
        var stillHeld: [KittyGraphics.ImageID] = []
        while !paneReplacementFitsLocked(id: id, bytes: bytes, pendingRelease: 0, keepsCurrent: keepsCurrent),
            let oldest = textureLastAccess.lazy.filter({
                $0.key != id && !self.visibleIDs.contains($0.key) && !stillHeld.contains($0.key)
            }).min(by: { $0.value < $1.value })?.key
        {
            if !releaseUnreferencedTextureLocked(oldest) { stillHeld.append(oldest) }
        }
        // The GPU-held ones are the only room left in this pane. Retire just
        // enough that their deinit, which bumps the budget generation, lifts
        // the block below. A release that already returned its bytes is not
        // counted again: that double count stopped the scan early and recorded
        // the block on the generation the release had just moved.
        if !paneReplacementFitsLocked(id: id, bytes: bytes, pendingRelease: 0, keepsCurrent: keepsCurrent) {
            var pending = 0
            for held in stillHeld {
                let heldBytes = textureBytes[held] ?? 0
                let reservedBefore = paneBudget.reservedBytes
                releaseTextureLocked(held)
                let freedNow = max(0, reservedBefore - paneBudget.reservedBytes)
                if freedNow < heldBytes { pending += heldBytes - freedNow }
                if paneReplacementFitsLocked(
                    id: id, bytes: bytes, pendingRelease: pending, keepsCurrent: keepsCurrent)
                {
                    break
                }
            }
        }
    }

    /// Move `id`'s budget onto `lease` and drop the cached texture, in one
    /// critical section. The old pixels stay until this returns true and the
    /// caller stores the new texture.
    func adoptReplacementLocked(
        _ lease: TextureLease, id: KittyGraphics.ImageID, generation: UInt64
    ) -> Bool {
        guard textures[id] != nil else { return false }
        let oldBytes = textureBytes[id] ?? 0
        guard paneBudget.tryReplace(releasing: oldBytes, reserving: lease.bytes) else {
            budgetBlocked[id] = budgetBlockLocked(generation)
            return false
        }
        guard globalBudget.tryReplace(releasing: oldBytes, reserving: lease.bytes) else {
            paneBudget.undoReplace(releasing: oldBytes, reserving: lease.bytes)
            budgetBlocked[id] = budgetBlockLocked(generation)
            return false
        }
        if let current = textures[id] { Self.lease(of: current)?.surrenderReservation() }
        detachCachedTextureLocked(id)
        lease.takeReservation()
        return true
    }

    /// Drops `id` when this cache is its last owner, so the lease returns its
    /// bytes before the call returns. A texture something else still holds is
    /// put back and stays charged. Caller holds `lock`.
    private func releaseUnreferencedTextureLocked(_ id: KittyGraphics.ImageID) -> Bool {
        guard var texture = textures[id] else { return false }
        let bytes = textureBytes[id] ?? 0
        textures[id] = nil
        if isKnownUniquelyReferenced(&texture) {
            textureBytes[id] = nil
            textureGenerations[id] = nil
            textureLastAccess[id] = nil
            textureBytesCached -= bytes
            return true
        }
        textures[id] = texture
        return false
    }

    /// Drops cache ownership; the texture's final owner returns quota.
    /// Caller holds `lock`.
    func releaseTextureLocked(_ id: KittyGraphics.ImageID) {
        guard let texture = textures[id] else { return }
        Self.lease(of: texture)?.retire()
        detachCachedTextureLocked(id)
    }

    private func detachCachedTextureLocked(_ id: KittyGraphics.ImageID) {
        guard let bytes = textureBytes.removeValue(forKey: id) else { return }
        textures.removeValue(forKey: id)
        textureGenerations[id] = nil
        textureLastAccess[id] = nil
        textureBytesCached -= bytes
    }

    /// Retry while evicted textures await retirement; cached images alone
    /// must not create a completion/redraw loop on idle panes.
    func noteGPUCompletion() {
        if paneBudget.retiredBytes > 0 { onImagesReady?() }
    }

    /// The cached texture, or nil: no decode, allocation or scheduling.
    func texture(
        for id: KittyGraphics.ImageID, when shouldUse: (MTLTexture) -> Bool = { _ in true }
    ) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        guard let texture = textures[id], shouldUse(texture) else { return nil }
        noteTextureAccessLocked(id)
        return texture
    }

    func noteTextureAccessLocked(_ id: KittyGraphics.ImageID) {
        accessClock &+= 1
        textureLastAccess[id] = accessClock
    }
}
