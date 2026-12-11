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
import Metal
import simd

/// Placements drawn from the texture cache, in the frame's one render pass.
nonisolated extension KittyImageRenderer {
    /// Draws visible placements in z-index then transmission order, placed
    /// like `TerminalRenderer.selectionQuads`, into the backend's open
    /// frame. Cache reads only: an uncached placement draws nothing this
    /// frame.
    func draw(
        table: ImagePlacementTable, viewport: ImageViewport, rect: CGRect, drawableSize: CGSize,
        backend: Metal4Backend, drawable: MTLDrawable? = nil
    ) {
        forEachVisiblePlacement(table: table, viewport: viewport) { instance, texture, sourceUVRect, receivedAt in
            singleQuad.removeAll(keepingCapacity: true)
            singleQuad.append(instance)
            backend.drawColorQuads(
                singleQuad, atlas: texture, rect: rect, drawableSize: drawableSize, imageUVRect: sourceUVRect,
                transient: true)
            if RenderMetrics.isEnabled, let receivedAt, let drawable {
                RenderMetrics.noteImagePresent(of: drawable, receivedAt: receivedAt)
            }
        }
    }

    /// The culling and quad math.
    private func forEachVisiblePlacement(
        table: ImagePlacementTable, viewport: ImageViewport,
        body: (QuadInstance, MTLTexture, SIMD4<Float>, TimeInterval?) -> Void
    ) {
        let cellWidth = viewport.cellWidth
        let cellHeight = viewport.cellHeight
        refreshPlacements(table, viewport: viewport)
        let placements = placementIndex.viewportPlacements
        guard !placements.isEmpty else { return }

        for placement in placements {
            // `totalPushed`, not `.count` (`TerminalRenderer.selectionQuads`).
            let viewportRow =
                ScrollbackCoordinates.reanchoredRow(
                    placement.row, from: placement.baseScrollbackTotal, to: viewport.scrollbackTotalPushed)
                + viewport.offset
            guard let texture = texture(for: placement.imageID, when: { texture in
                let rows = placement.rows ?? max(1, Int((Float(texture.height) / cellHeight).rounded(.up)))
                return viewportRow + rows > 0 && viewportRow < viewport.rows
            }) else { continue }
            let columns = placement.columns ?? max(1, Int((Float(texture.width) / cellWidth).rounded(.up)))
            let placementRows = placement.rows ?? max(1, Int((Float(texture.height) / cellHeight).rounded(.up)))

            let instance = QuadInstance(
                origin: .init(Float(placement.column) * cellWidth, Float(viewportRow) * cellHeight),
                size: .init(placement.displayPixelWidth.map(Float.init) ?? Float(columns) * cellWidth,
                            placement.displayPixelHeight.map(Float.init) ?? Float(placementRows) * cellHeight),
                color: .one, atlasIndex: .max)
            // The arrival time is a metric only: no image lookup per frame without it.
            let receivedAt = RenderMetrics.isEnabled ? table.image(placement.imageID)?.receivedAt : nil
            body(instance, texture, Self.sourceUVRect(for: placement), receivedAt)
        }
    }

    static func sourceUVRect(for placement: KittyGraphics.Placement) -> SIMD4<Float> {
        .init(0, placement.sourceTop, 1, placement.sourceBottom - placement.sourceTop)
    }
}

// MARK: - Viewport

nonisolated extension KittyImageRenderer {
    struct PlacementIndex {
        private struct Entry {
            var placement: KittyGraphics.Placement
            var order: Int
            var top: Int
            var end: Int
        }

        private var frameTableIdentity: UUID?
        private var frameTableRevision: UInt64 = 0
        private var placementsByEnd: [Entry] = []
        private var lastViewport: ImageViewport?
        private(set) var frameLiveIDs: Set<KittyGraphics.ImageID> = []
        private(set) var viewportPlacements: [KittyGraphics.Placement] = []

        mutating func refresh(_ table: ImagePlacementTable, viewport: ImageViewport) -> Bool {
            let changed = frameTableIdentity != table.identity || frameTableRevision != table.revision
            if changed {
                frameTableIdentity = table.identity
                frameTableRevision = table.revision
            }
            let rebuildIndex = changed || lastViewport?.cellHeight != viewport.cellHeight
            if rebuildIndex {
                let placements = table.orderedPlacements()
                frameLiveIDs = Set(placements.map(\.imageID))
                placementsByEnd = placements.enumerated().map { order, placement in
                    let top = placement.row + placement.baseScrollbackTotal
                    let image = table.image(placement.imageID)
                    let height = image.flatMap { data in
                        data.format == .png || data.format == .gif ? nil : data.height
                    }
                    let rows = placement.rows ?? height.flatMap {
                        $0 > 0 ? max(1, Int((Float($0) / viewport.cellHeight).rounded(.up))) : nil
                    }
                    return Entry(placement: placement, order: order, top: top,
                        end: rows.map { top + $0 } ?? Int.max)
                }.sorted { $0.end < $1.end }
            }
            if rebuildIndex || lastViewport != viewport {
                lastViewport = viewport
                let top = viewport.scrollbackTotalPushed - viewport.offset
                let bottom = top + viewport.rows
                var first = 0
                var end = placementsByEnd.count
                while first < end {
                    let middle = (first + end) / 2
                    if placementsByEnd[middle].end <= top { first = middle + 1 } else { end = middle }
                }
                viewportPlacements = placementsByEnd[first...]
                    .filter { $0.top < bottom }
                    .sorted {
                        let left = $0.placement.zIndex
                        let right = $1.placement.zIndex
                        return left == right ? $0.order < $1.order : left < right
                    }
                    .map(\.placement)
            }
            return changed
        }
    }
}
