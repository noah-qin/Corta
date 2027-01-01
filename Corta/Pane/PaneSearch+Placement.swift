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

import AppKit
import CortaTerminal

extension PaneSearch {
    // MARK: - Placement

    /// Gap between a bottom-placed bar and the pane's bottom edge.
    static let bottomMargin: CGFloat = 10

    /// Stack the controls before reaching the minimum width of the single row.
    func updateBarLayout(for paneWidth: CGFloat) {
        let compact = paneWidth < 400
        if barModel.isCompact != compact { barModel.isCompact = compact }
    }

    /// Keeps the bar off what the user is looking at. Top-right is home; while
    /// the cursor or the current match would sit under it there, it moves to
    /// the bottom-right, and comes back once the top is clear. A pane too short
    /// for either to be clear stays where it is.
    ///
    /// Called when the bar opens, when output arrives, when the viewport
    /// scrolls and when the current match changes — a few rect comparisons,
    /// on the main thread, only while a bar is open.
    func placeClearOfContent() {
        guard let container = bar, let top = topConstraint, let bottom = bottomConstraint,
            let host, let terminalView = host.terminalView
        else { return }
        let view = host.view
        updateBarLayout(for: view.bounds.width)
        let topInset = host.topInset
        // A tab bar appearing moves the chrome; keep the top slot under it.
        if top.constant != topInset + 2 { top.constant = topInset + 2 }
        let size = container.frame.size
        guard size.width > 0, size.height > 0 else { return }
        let bounds = view.bounds
        let x = bounds.maxX - 14 - size.width
        // In `view`'s own coordinates, whichever way up it is.
        func frame(distanceFromTop: CGFloat) -> CGRect {
            let y =
                view.isFlipped ? distanceFromTop : bounds.height - distanceFromTop - size.height
            return CGRect(x: x, y: y, width: size.width, height: size.height)
        }
        // A little slack, so a row brushing the pill's shadow counts.
        let topFrame = frame(distanceFromTop: topInset + 2).insetBy(dx: -4, dy: -4)
        let bottomFrame = frame(
            distanceFromTop: bounds.height - Self.bottomMargin - size.height).insetBy(dx: -4, dy: -4)
        let obstacles = obstacleRects(
            in: view, terminalView: terminalView, host: host, near: [topFrame, bottomFrame])
        func isClear(_ frame: CGRect) -> Bool {
            !obstacles.contains { $0.intersects(frame) }
        }
        let wantsBottom: Bool
        if isClear(topFrame) {
            wantsBottom = false
        } else if isClear(bottomFrame) {
            wantsBottom = true
        } else {
            return
        }
        guard wantsBottom != bottom.isActive else { return }
        top.isActive = !wantsBottom
        bottom.isActive = wantsBottom
        // A fade, not a slide across the output; at once under Reduce Motion.
        container.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = SystemAccessibility.duration(0.15)
            container.animator().alphaValue = 1
        }
    }

    /// Only read the cursor's row when the other half of a wide glyph
    /// could change whether either slot is clear.
    static func cursorObstacle(_ cell: CGRect, near slots: [CGRect], snapshot: () -> Grid?) -> CGRect {
        let expanded = cell.insetBy(dx: -cell.width, dy: 0)
        guard slots.contains(where: { !$0.intersects(cell) && $0.intersects(expanded) }),
            let grid = snapshot()
        else { return cell }
        let attributes = grid.line(grid.cursor.row)[grid.cursor.column].attributes
        if attributes.contains(.wide) { return cell.union(cell.offsetBy(dx: cell.width, dy: 0)) }
        if attributes.contains(.wideSpacer) { return cell.union(cell.offsetBy(dx: -cell.width, dy: 0)) }
        return cell
    }

    /// The cursor and the current match, in the pane's coordinates.
    private func obstacleRects(
        in view: NSView, terminalView: TerminalView, host: PaneSearchHost, near slots: [CGRect]
    ) -> [CGRect] {
        var cached: Grid?
        func snapshot() -> Grid? {
            if let cached { return cached }
            cached = host.snapshot()
            return cached
        }
        var obstacles: [CGRect] = []
        let cursor = host.scrollOffset == 0 ? terminalView.cursorRectProvider?() : nil
        if let cursor {
            let cell = terminalView.convert(cursor, to: view)
            obstacles.append(Self.cursorObstacle(cell, near: slots, snapshot: snapshot))
        }
        // Found again only when the match, the viewport or the cursor moved:
        // output that moves none of them leaves the rect where it was.
        if let index = currentMatchIndex {
            let key = MatchRectKey(
                index: index, matchesTotalPushed: matchesTotalPushed, matchesGeneration: generation,
                scrollOffset: host.scrollOffset, cursor: cursor, liveTotalPushed: host.liveTotalPushed())
            if key != matchRectKey {
                matchRectKey = key
                matchRect = currentMatchRect(in: terminalView, host: host, grid: snapshot())
            }
        } else {
            matchRectKey = nil
            matchRect = nil
        }
        if let match = matchRect {
            obstacles.append(terminalView.convert(match, to: view))
        }
        return obstacles
    }

    /// The current match's first visible row, in terminal-view coordinates;
    /// `nil` when there is none or it is scrolled out of view.
    private func currentMatchRect(in terminalView: TerminalView, host: PaneSearchHost, grid: Grid?) -> CGRect? {
        guard let index = currentMatchIndex, matches.indices.contains(index), let grid else { return nil }
        let match = matches[index]
        let cell = terminalView.cellSize
        let row = liveRow(match.start.row, in: grid)
        let screenRow = row + host.scrollOffset
        guard screenRow >= 0, screenRow < grid.rows else { return nil }
        // Search maps the final scalar to its lead cell. Keep the bar off
        // the other half as well, even for a match in scrollback.
        let endColumn: Int
        if match.end.row == match.start.row {
            let last = grid.documentLine(row)[match.end.column]
            endColumn = min(grid.columns, match.end.column + (last.attributes.contains(.wide) ? 2 : 1))
        } else {
            endColumn = grid.columns
        }
        return CGRect(
            x: TerminalLayout.insets.left + CGFloat(match.start.column) * cell.width,
            y: host.topInset + CGFloat(screenRow) * cell.height,
            width: CGFloat(max(1, endColumn - match.start.column)) * cell.width,
            height: cell.height)
    }
}
