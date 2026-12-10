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
import CortaTerminal
import Foundation
import ImageIO
import Metal
import ObjectiveC
import Synchronization
import simd

/// Decodes Kitty graphics images into textures and draws each placement as
/// one instanced quad through the colour pipeline, the one colour emoji use
/// (`quad_fragment_color`), in the frame's one render pass. A placement is just a rect, so
/// no new pipeline.
///
/// **Decoding.** RGB/RGBA are reordered to premultiplied bgra by hand; PNG
/// is decoded by `corta-image-decoder`, sandboxed, out of process
/// (`ImageDecoderProcess`), which reads the dimensions off the header and
/// checks them against `KittyGraphics.maximumImageDimension`/
/// `maximumImagePixels` before decoding: a few header bytes can claim a
/// 40 GB decode.
///
/// **Off the frame path.** `update(table:...)` (from
/// `TerminalRenderer.updateInstances`) only schedules decodes, which run on
/// `decodeScheduler` with the texture upload; `draw` and `texture(for:)` are
/// cache lookups. A placement that has never decoded draws nothing, and
/// `onImagesReady` asks for a frame when one lands. A re-transmission keeps
/// drawing the texture it already has until the replacement is installed, so
/// a stream of the same image id does not blank between frames. Placements
/// provably offscreen aren't decoded until they scroll in; a bare PNG with
/// no known cell extent decodes eagerly.
///
/// **Caching.** One texture per image id, pruned in `update` once nothing
/// places it (including the last placement). A re-transmission bumps the
/// table's per-image store generation. The cached texture stays up until
/// that generation's decode is installed.
///
/// **Budgets.** Per pane (`textureByteBudget`, evicting least-recently
/// used; an image over the whole budget is never cached) and app-wide
/// (`GlobalTextureBudget`: skipped, retried when its generation moves).
/// Decode and allocation failures draw nothing and are remembered per store
/// generation, so a re-transmission retries.
///
/// **Threading.** `update`, `draw` and the test seam run on the main
/// thread; decodes install from the scheduler's queue. All mutable state is
/// behind `lock`, held only for dictionary work, never across a decode or
/// an allocation — hence `@unchecked Sendable`. `onImagesReady` fires on
/// the installing thread.
///
/// **Test seam.** `makeTexture`, `decodeImage` and `decodeScheduler` are
/// injectable; `texture(for:data:)` runs the pipeline synchronously, and
/// `texture(for:)`, `cachedTextureBytes` and `textureCount` are internal
/// for inspection.
nonisolated final class KittyImageRenderer: @unchecked Sendable {
    let device: MTLDevice
    let usesSharedPixels: Bool
    /// Created on the first shared-pixel upload, under `lock`: a pane that
    /// never shows an image never owns a queue.
    var uploadQueue: MTLCommandQueue?
    let makeTextureImpl: (MTLTextureDescriptor) -> MTLTexture?
    private let decodeImageImpl: (KittyGraphics.ImageData) -> DecodeOutcome
    let transientRetryDelay: TimeInterval
    /// Runs as an upload begins its wait for the GPU, for tests to look then.
    let uploadWaitGate: (@Sendable () -> Void)?
    private let decodeScheduler: (@escaping @Sendable () -> Void) -> Void
    private let textureByteBudget: Int
    private let globalBudget: GlobalTextureBudget
    private let paneBudget: GlobalTextureBudget
    static let decodeBudget = GlobalTextureBudget(limit: 2)
    /// One decode this pane may run without a `decodeBudget` slot. A stream
    /// of replacements would otherwise stall behind other panes' images: the
    /// app-wide budget is two, and a frame that cannot get one is not drawn.
    let paneDecodeSlot = GlobalTextureBudget(limit: 1)
    /// Uploads waiting on the GPU without a decode permit. Past it one keeps
    /// its permit, so a GPU that stopped answering costs this many threads and
    /// then slows the decodes behind it, rather than taking a thread per image.
    static let uploadWaitBudget = GlobalTextureBudget(limit: 8)
    static let decodeFinished = Notification.Name("Corta.imageDecodeFinished")
    private var decodeObserver: NSObjectProtocol?
    final class TextureLeaseKey: Sendable {}
    static let textureLeaseKey = TextureLeaseKey()

    /// A background decode installed a texture; schedule a frame. Called on
    /// the installing thread. Any pane's decode finishing calls it, from a
    /// decode or GPU-completion thread, while the pane sets it on main: the
    /// closure is read and written under its own lock.
    var onImagesReady: (@Sendable () -> Void)? {
        get { imagesReady.withLock { $0 } }
        set { imagesReady.withLock { $0 = newValue } }
    }
    private let imagesReady = Mutex<(@Sendable () -> Void)?>(nil)

    let lock = NSLock()
    private var textures: [KittyGraphics.ImageID: MTLTexture] = [:]
    /// Cached texture sizes (`width * height * 4`).
    private var textureBytes: [KittyGraphics.ImageID: Int] = [:]
    /// Least-recently-used first: the eviction order.
    private var textureAccessOrder: [KittyGraphics.ImageID] = []
    /// Sum of cached sizes; leases also charge textures retained after eviction.
    private var textureBytesCached = 0
    /// The store generation each texture was decoded from; a mismatch means a
    /// re-transmission. The test seam uses 0, real transmissions start at 1.
    private var textureGenerations: [KittyGraphics.ImageID: UInt64] = [:]
    /// Decode or allocation failures by store generation, so a broken image
    /// isn't retried every frame but a re-transmission is.
    var failedGenerations: [KittyGraphics.ImageID: UInt64] = [:]
    /// Decodes that failed for want of something that may come back — room in
    /// the mapping budget, a descriptor, the helper — which the image's own
    /// bytes had no part in: tried again later, a few times (`DecodeOutcome`).
    var transientFailures: [KittyGraphics.ImageID: TransientFailure] = [:]
    /// Images skipped for a full global budget, with the budget generation
    /// seen; retried once it moves, since another pane's release is otherwise
    /// invisible here.
    private var budgetBlocked: [KittyGraphics.ImageID: BudgetBlock] = [:]
    /// The generations a budget block waits on: any of them moving retries it.
    private struct BudgetBlock {
        var storeGeneration: UInt64
        var globalGeneration: Int
        var paneGeneration: Int
        var visibilityGeneration: Int
    }
    /// Images the last `update` found potentially on screen. Never evicted to
    /// make room: when visible images alone overflow the pane budget, evicting
    /// one to install another made the next frame decode it again, and the
    /// pair took turns for as long as both were on screen — a 64 MB decode a
    /// frame from a few kilobytes of output. The overflow waits instead.
    private var visibleIDs: Set<KittyGraphics.ImageID> = []
    /// Bumped when `visibleIDs` changes, which retries what overflow blocked.
    private var visibilityGeneration = 0
    /// Bytes a PNG decoded to, by store generation: its size is unknown until
    /// then, and knowing it lets a blocked PNG wait without decoding again.
    private var knownDecodedBytes: [KittyGraphics.ImageID: (generation: UInt64, bytes: Int)] = [:]
    /// Running decodes and the store generation they started with.
    private var inFlight: [KittyGraphics.ImageID: UInt64] = [:]
    /// The newest bytes that arrived while `inFlight` was set. Installed
    /// after the running decode, which is shown rather than discarded.
    private var pendingRetransmit: [KittyGraphics.ImageID: PendingFrame] = [:]
    private struct PendingFrame {
        var generation: UInt64
        var data: KittyGraphics.ImageData
    }
    private var desiredGenerations: [KittyGraphics.ImageID: UInt64] = [:]

    /// The rows a frame shows, and the cell size images are placed in.
    struct ImageViewport {
        var rows: Int
        /// Rows scrolled back into history.
        var offset: Int
        var scrollbackTotalPushed: Int
        var cellWidth: Float
        var cellHeight: Float
    }

    var textureCount: Int { lock.withLock { textures.count } }

    var cachedTextureBytes: Int { lock.withLock { textureBytesCached } }

    init(
        device: MTLDevice,
        textureByteBudget: Int = KittyGraphics.maximumPaneTextureBytes,
        globalBudget: GlobalTextureBudget = .shared,
        decodeImage: ((KittyGraphics.ImageData) -> DecodedImage?)? = nil,
        decodeOutcome: ((KittyGraphics.ImageData) -> DecodeOutcome)? = nil,
        transientRetryDelay: TimeInterval = KittyImageRenderer.transientRetryDelay,
        decodeScheduler: ((@escaping @Sendable () -> Void) -> Void)? = nil,
        uploadWaitGate: (@Sendable () -> Void)? = nil,
        // Last, so a trailing closure binds here.
        makeTexture: ((MTLTextureDescriptor) -> MTLTexture?)? = nil
    ) {
        self.device = device
        self.usesSharedPixels = makeTexture == nil
        self.textureByteBudget = textureByteBudget
        self.globalBudget = globalBudget
        self.paneBudget = GlobalTextureBudget(limit: textureByteBudget)
        self.makeTextureImpl = makeTexture ?? { device.makeTexture(descriptor: $0) }
        self.transientRetryDelay = transientRetryDelay
        self.uploadWaitGate = uploadWaitGate
        self.decodeImageImpl = decodeOutcome ?? decodeImage.map { decode in
            { data in decode(data).map(DecodeOutcome.decoded) ?? .refused }
        } ?? { data in
            Self.decodeOutcome(data, alignment: device.minimumLinearTextureAlignment(for: .bgra8Unorm))
        }
        self.decodeScheduler = decodeScheduler ?? {
            DispatchQueue.global(qos: .userInitiated).async(execute: $0)
        }
        decodeObserver = NotificationCenter.default.addObserver(
            forName: Self.decodeFinished, object: nil, queue: nil
        ) { [weak self] note in
            guard let self, note.object as AnyObject? !== self else { return }
            self.onImagesReady?()
        }
    }

    deinit {
        if let decodeObserver { NotificationCenter.default.removeObserver(decodeObserver) }
        for texture in textures.values { Self.lease(of: texture)?.retire() }
        // Reservations belong to textures, including those retained by Metal.
    }

    /// The per-frame entry point (never from `draw`, and never decodes
    /// inline): prunes unreferenced textures and schedules decodes for new
    /// or newly visible placements. A re-transmission keeps its texture.
    func update(table: ImagePlacementTable, viewport: ImageViewport) {
        refreshPlacements(table)
        let placements = framePlacements
        let liveIDs = frameLiveIDs
        let toSchedule: [DecodeJob] = lock.withLock {
            pruneLocked(keeping: liveIDs, table: table)
            let visible = visibleImagesLocked(placements, table: table, viewport: viewport)
            knownDecodedBytes = knownDecodedBytes.filter { liveIDs.contains($0.key) }
            if visible != visibleIDs {
                visibleIDs = visible
                visibilityGeneration &+= 1
            }
            return placements.compactMap {
                decodeJobLocked(for: $0.imageID, table: table, visible: visible)
            }
        }

        for job in toSchedule { schedule(job) }
    }

    private var frameTableIdentity: UUID?
    private var frameTableRevision: UInt64 = 0
    private var framePlacements: [KittyGraphics.Placement] = []
    var frameDrawPlacements: [KittyGraphics.Placement] = []
    private var frameLiveIDs: Set<KittyGraphics.ImageID> = []
    var singleQuad: ContiguousArray<QuadInstance> = []

    func refreshPlacements(_ table: ImagePlacementTable) {
        guard frameTableIdentity != table.identity || frameTableRevision != table.revision else { return }
        frameTableIdentity = table.identity
        frameTableRevision = table.revision
        framePlacements = table.orderedPlacements()
        frameDrawPlacements = framePlacements.sorted { $0.zIndex < $1.zIndex }
        frameLiveIDs = Set(framePlacements.map(\.imageID))
    }

}

// MARK: - Scheduling, decoding and uploading

nonisolated extension KittyImageRenderer {
    private struct DecodeJob {
        var id: KittyGraphics.ImageID
        var generation: UInt64
        var data: KittyGraphics.ImageData
        var permit: DecodePermit
    }

    private func schedule(_ job: DecodeJob) {
        decodeScheduler { [weak self] in
            defer { job.permit.release() }
            self?.decodeAndInstall(id: job.id, generation: job.generation, data: job.data, permit: job.permit)
        }
    }

    /// A block on the budgets as they stand; caller holds `lock`.
    private func budgetBlockLocked(_ generation: UInt64) -> BudgetBlock {
        BudgetBlock(
            storeGeneration: generation, globalGeneration: globalBudget.generation,
            paneGeneration: paneBudget.generation, visibilityGeneration: visibilityGeneration)
    }

    /// Releases textures and forgets failures and budget blocks for images
    /// the table no longer holds. The table keeps the bytes, so a later
    /// re-placement re-decodes.
    private func pruneLocked(keeping liveIDs: Set<KittyGraphics.ImageID>, table: ImagePlacementTable) {
        for id in textures.keys where !liveIDs.contains(id) {
            releaseTextureLocked(id)
        }
        failedGenerations = failedGenerations.filter { liveIDs.contains($0.key) }
        transientFailures = transientFailures.filter { liveIDs.contains($0.key) }
        budgetBlocked = budgetBlocked.filter { liveIDs.contains($0.key) }
        desiredGenerations = Dictionary(uniqueKeysWithValues: liveIDs.compactMap { id in
            table.storeGeneration(for: id).map { (id, $0) }
        })
        pendingRetransmit = pendingRetransmit.filter { desiredGenerations[$0.key] == $0.value.generation }
    }

    /// The images some placement may show in the viewport. One pass, and
    /// none at all (no allocation) for a pane without images.
    private func visibleImagesLocked(
        _ placements: [KittyGraphics.Placement], table: ImagePlacementTable, viewport: ImageViewport
    ) -> Set<KittyGraphics.ImageID> {
        var visible = Set<KittyGraphics.ImageID>()
        for placement in placements where !visible.contains(placement.imageID) {
            guard let data = table.image(placement.imageID),
                Self.isPotentiallyVisible(
                    placement, pixelHeight: data.height > 0 ? data.height : textures[placement.imageID]?.height,
                    viewport: viewport)
            else { continue }
            visible.insert(placement.imageID)
        }
        return visible
    }

    /// A decode to schedule for `id`, reserved and marked in flight, or
    /// `nil` when its texture is current, it failed, a decode is running, it
    /// is off screen or it cannot fit the budget. A running decode keeps the
    /// texture it started from; the newest bytes wait in `pendingRetransmit`
    /// and are decoded when that one finishes.
    private func decodeJobLocked(
        for id: KittyGraphics.ImageID, table: ImagePlacementTable, visible: Set<KittyGraphics.ImageID>
    ) -> DecodeJob? {
        guard let data = table.image(id),
            let generation = table.storeGeneration(for: id)
        else { return nil }
        if textureGenerations[id] == generation, textures[id] != nil { return nil }
        guard failedGenerations[id] != generation else { return nil }
        guard !isWaitingOutTransientFailureLocked(id, generation: generation) else { return nil }
        if inFlight[id] != nil {
            if inFlight[id] != generation {
                pendingRetransmit[id] = PendingFrame(generation: generation, data: data)
            }
            return nil
        }
        pendingRetransmit[id] = nil
        return admitLocked(id: id, generation: generation, data: data, visible: visible, streaming: textures[id] != nil)
    }

    /// Reserves a decode permit and marks `id` in flight. `streaming` uses
    /// this pane's own slot so a replacement does not wait on `decodeBudget`.
    /// Caller holds `lock`.
    private func admitLocked(
        id: KittyGraphics.ImageID, generation: UInt64, data: KittyGraphics.ImageData,
        visible: Set<KittyGraphics.ImageID>?, streaming: Bool
    ) -> DecodeJob? {
        guard !isBudgetBlockedLocked(id, generation: generation) else { return nil }
        if let visible {
            guard visible.contains(id) else { return nil }
        } else if !visibleIDs.contains(id) {
            return nil
        }
        guard data.bytes.count <= 64 * 1024 * 1024 else {
            failedGenerations[id] = generation
            return nil
        }
        // Known not to fit beside the visible textures, which are never
        // evicted: wait without decoding — a blocked image retried on every
        // visibility change was a full decode each time.
        if let needed = decodedBytes(of: data, id: id, generation: generation),
            needed > textureByteBudget - visibleTextureBytes(excluding: id)
        {
            budgetBlocked[id] = budgetBlockLocked(generation)
            return nil
        }
        guard let permit = makeDecodePermitLocked(streaming: streaming) else { return nil }
        inFlight[id] = generation
        return DecodeJob(id: id, generation: generation, data: data, permit: permit)
    }

    /// The newest frame recorded while a decode was running, if it is still
    /// the one the table wants. Caller holds `lock`.
    private func takeFollowUpLocked(_ id: KittyGraphics.ImageID) -> DecodeJob? {
        guard inFlight[id] == nil, let pending = pendingRetransmit[id],
            desiredGenerations[id] == pending.generation
        else { return nil }
        pendingRetransmit[id] = nil
        return admitLocked(
            id: id, generation: pending.generation, data: pending.data, visible: nil, streaming: true)
    }

    private func makeDecodePermitLocked(streaming: Bool) -> DecodePermit? {
        if streaming, paneDecodeSlot.tryReserve(1) {
            return DecodePermit(budget: paneDecodeSlot)
        }
        guard Self.decodeBudget.tryReserve(1) else { return nil }
        return DecodePermit(budget: Self.decodeBudget)
    }

    /// Whether `id` still waits on a budget block for `generation`. A block
    /// lifts, and is forgotten, once either budget or the visible set has
    /// moved. Caller holds `lock`.
    private func isBudgetBlockedLocked(_ id: KittyGraphics.ImageID, generation: UInt64) -> Bool {
        guard let blocked = budgetBlocked[id], blocked.storeGeneration == generation else { return false }
        guard blocked.globalGeneration != globalBudget.generation
            || blocked.paneGeneration != paneBudget.generation
            || blocked.visibilityGeneration != visibilityGeneration
        else { return true }
        budgetBlocked[id] = nil
        return false
    }

    /// Texture bytes an image needs, before decoding it: from the header for
    /// raw pixels, from an earlier decode for a PNG. `nil` until a PNG decodes.
    private func decodedBytes(
        of data: KittyGraphics.ImageData, id: KittyGraphics.ImageID, generation: UInt64
    ) -> Int? {
        if data.format != .png, data.format != .gif, data.width > 0, data.height > 0 {
            return data.width * data.height * 4
        }
        guard let known = knownDecodedBytes[id], known.generation == generation else { return nil }
        return known.bytes
    }

    /// What the visible textures other than `id` hold; caller holds `lock`.
    private func visibleTextureBytes(excluding id: KittyGraphics.ImageID) -> Int {
        visibleIDs.reduce(0) { $0 + ($1 == id ? 0 : textureBytes[$1] ?? 0) }
    }

    /// Conservative check for scheduling only: provably offscreen placements
    /// wait. A PNG without `c=`/`r=` has no known extent until it has decoded
    /// once (`pixelHeight` is then its texture's) and answers true, or it would
    /// never decode — nor, being "visible", ever be evicted. `draw` checks
    /// exactly.
    private static func isPotentiallyVisible(
        _ placement: KittyGraphics.Placement, pixelHeight: Int?, viewport: ImageViewport
    ) -> Bool {
        let placementRows: Int?
        if let rows = placement.rows {
            placementRows = rows
        } else if let pixelHeight, pixelHeight > 0 {
            placementRows = max(1, Int((Float(pixelHeight) / viewport.cellHeight).rounded(.up)))
        } else {
            placementRows = nil
        }
        guard let placementRows else { return true }
        // `totalPushed`, not `.count` (`TerminalRenderer.selectionQuads`).
        let viewportRow =
            ScrollbackCoordinates.reanchoredRow(
                placement.row, from: placement.baseScrollbackTotal, to: viewport.scrollbackTotalPushed)
            + viewport.offset
        return viewportRow + placementRows > 0 && viewportRow < viewport.rows
    }

    /// The decode, allocation and upload, on `decodeScheduler` (or inline for
    /// the test seam).
    private func decodeAndInstall(
        id: KittyGraphics.ImageID, generation: UInt64, data: KittyGraphics.ImageData,
        permit: DecodePermit? = nil
    ) {
        if generation != 0 {
            switch lock.withLock({ beginDecodeLocked(id: id, generation: generation) }) {
            case .drop:
                return
            case .superseded:
                // These bytes were replaced before the decode started. The
                // newest frame is already recorded; decode that, not this.
                chainFollowUp(permit, id: id, installed: false)
                return
            case .proceed:
                break
            }
        }
        let outcome = decodeImageImpl(data)
        var decoded: DecodedImage?
        if case .decoded(let image) = outcome { decoded = image }
        scheduleRetryIfUnavailable(outcome, id: id, generation: generation)
        let lease: TextureLease? = lock.withLock {
            var lease: TextureLease?
            if isRelevantLocked(id: id, generation: generation), !outcome.isUnavailable {
                transientFailures[id] = nil
                lease = reserveLocked(id: id, generation: generation, decoded: decoded)
            }
            if lease == nil, inFlight[id] == generation { inFlight[id] = nil }
            return lease
        }
        guard let decoded, let lease else {
            // A newer frame may have arrived while this one failed or was
            // refused. It was recorded; decode it now rather than waiting
            // for the next `update`.
            chainFollowUp(permit, id: id, installed: false)
            return
        }
        // Allocation and GPU completion must never hold the cache lock: a
        // hung upload cannot stall the main thread or bounded teardown.
        let made = makeTexture(from: decoded, lease: lease, permit: permit)
        let installed = lock.withLock {
            install(made, lease: lease, id: id, generation: generation)
        }
        // Its permit may have gone before the upload's wait (`uploadWaitBudget`),
        // so that release's wake came too early to draw this.
        chainFollowUp(permit, id: id, installed: installed)
    }

    /// Releases this decode's slot, then decodes the newest frame recorded
    /// while it ran. The slot has to be free first: the follow-up asks for
    /// the pane's own. Releasing with `whileWorking` does not wake this
    /// pane, so a decode that neither installs nor chains still asks for a
    /// frame — otherwise other images waiting on a permit stay queued.
    private func chainFollowUp(_ permit: DecodePermit?, id: KittyGraphics.ImageID, installed: Bool) {
        permit?.release(whileWorking: self)
        let follow = lock.withLock { takeFollowUpLocked(id) }
        if let follow { schedule(follow) }
        if installed || follow == nil { onImagesReady?() }
    }

    /// Whether the decode that is about to run should still run. A generation
    /// the table has already replaced is not decoded; the newest frame is
    /// queued instead. Caller holds `lock`.
    private enum DecodeStart { case proceed, drop, superseded }
    private func beginDecodeLocked(id: KittyGraphics.ImageID, generation: UInt64) -> DecodeStart {
        guard inFlight[id] == generation else { return .drop }
        guard desiredGenerations[id] != nil else {
            inFlight[id] = nil
            pendingRetransmit[id] = nil
            return .drop
        }
        guard desiredGenerations[id] == generation else {
            inFlight[id] = nil
            return .superseded
        }
        return .proceed
    }

    /// Caller holds `lock`.
    private func install(
        _ made: TextureUpload, lease: TextureLease, id: KittyGraphics.ImageID, generation: UInt64
    ) -> Bool {
        let stillRelevant = isRelevantLocked(id: id, generation: generation)
        if inFlight[id] == generation { inFlight[id] = nil }
        if stillRelevant, case .made(let texture) = made {
            let ready = lease.hasReservation || adoptReplacementLocked(lease, id: id, generation: generation)
            if lease.hasReservation { releaseTextureLocked(id) }
            if ready {
                textures[id] = texture
                textureBytes[id] = lease.bytes
                textureGenerations[id] = generation
                textureBytesCached += lease.bytes
                textureAccessOrder.append(id)
                return true
            }
        }
        lease.retire()
        switch made {
        case .made: break
        case .failed where stillRelevant:
            failedGenerations[id] = generation
        case .gpuBusy where stillRelevant:
            // A GPU that did not finish the upload in time is transient,
            // not a broken image: retry as an image that met a full
            // budget does, once a texture is freed or visibility moves.
            budgetBlocked[id] = budgetBlockLocked(generation)
        default: break
        }
        return false
    }

    private func scheduleRetryIfUnavailable(
        _ outcome: DecodeOutcome, id: KittyGraphics.ImageID, generation: UInt64
    ) {
        let retryDelay: TimeInterval? = lock.withLock {
            // Only the generation the table still wants. A newer frame is
            // decoded by the follow-up, not retried from these bytes.
            guard case .unavailable = outcome else { return nil }
            if generation != 0 {
                guard inFlight[id] == generation, desiredGenerations[id] == generation else { return nil }
            }
            return noteTransientFailureLocked(id: id, generation: generation)
        }
        guard let retryDelay else { return }
        // Nothing else would ask: no budget or visibility change is coming.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            self?.onImagesReady?()
        }
    }

    /// Still wanted: a synchronous request (generation 0), or the running
    /// decode of an image the table still holds. A newer generation does not
    /// discard this one — it is shown, then the newest is decoded. Caller
    /// holds `lock`.
    private func isRelevantLocked(id: KittyGraphics.ImageID, generation: UInt64) -> Bool {
        generation == 0 || (inFlight[id] == generation && desiredGenerations[id] != nil)
    }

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
    private func reserveLocked(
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
        // Hidden textures, oldest first. One this cache owns alone frees its
        // reservation now. One the GPU still holds is left in place so a later
        // freeable texture is still reached.
        var stillHeld: [KittyGraphics.ImageID] = []
        while !paneReplacementFitsLocked(id: id, bytes: bytes, pendingRelease: 0, keepsCurrent: keepsCurrent),
            let oldest = textureAccessOrder.first(where: {
                $0 != id && !visibleIDs.contains($0) && !stillHeld.contains($0)
            })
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

    /// Move `id`'s budget onto `lease` and drop the cached texture, in one
    /// critical section. The old pixels stay until this returns true and the
    /// caller stores the new texture.
    private func adoptReplacementLocked(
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
            textureAccessOrder.removeAll { $0 == id }
            textureBytesCached -= bytes
            return true
        }
        textures[id] = texture
        return false
    }

    /// Drops cache ownership; the texture's final owner returns quota.
    /// Caller holds `lock`.
    private func releaseTextureLocked(_ id: KittyGraphics.ImageID) {
        guard let texture = textures[id] else { return }
        Self.lease(of: texture)?.retire()
        detachCachedTextureLocked(id)
    }

    private func detachCachedTextureLocked(_ id: KittyGraphics.ImageID) {
        guard let bytes = textureBytes.removeValue(forKey: id) else { return }
        textures.removeValue(forKey: id)
        textureGenerations[id] = nil
        textureAccessOrder.removeAll { $0 == id }
        textureBytesCached -= bytes
    }

    /// Retry while evicted textures await retirement; cached images alone
    /// must not create a completion/redraw loop on idle panes.
    func noteGPUCompletion() {
        if paneBudget.retiredBytes > 0 { onImagesReady?() }
    }

    /// The cached texture, or nil: no decode, allocation or scheduling.
    func texture(for id: KittyGraphics.ImageID) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        guard let texture = textures[id] else { return nil }
        textureAccessOrder.removeAll { $0 == id }
        textureAccessOrder.append(id)
        return texture
    }

    /// Test seam: decodes and installs inline at generation 0. Production
    /// uses `update`.
    func texture(for id: KittyGraphics.ImageID, data: KittyGraphics.ImageData) -> MTLTexture? {
        enum Cached { case hit(MTLTexture), refused, decode }
        let cached: Cached = lock.withLock {
            if let texture = textures[id], textureGenerations[id] == 0 {
                textureAccessOrder.removeAll { $0 == id }
                textureAccessOrder.append(id)
                return .hit(texture)
            }
            if failedGenerations[id] == 0 { return .refused }
            if let blocked = budgetBlocked[id], blocked.storeGeneration == 0 {
                guard blocked.globalGeneration != globalBudget.generation
                    || blocked.paneGeneration != paneBudget.generation else { return .refused }
                budgetBlocked[id] = nil
            }
            return .decode
        }
        switch cached {
        case .hit(let texture): return texture
        case .refused: return nil
        case .decode: break
        }
        decodeAndInstall(id: id, generation: 0, data: data)
        return texture(for: id)
    }
}
