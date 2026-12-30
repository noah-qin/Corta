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
import Testing

@testable import Corta

/// The binary layout tree. Exercised with plain `NSView`s: the tree
/// surgery is view-hierarchy work and needs no session, no Metal and no
/// window.
@MainActor
struct SplitTreeTests {
    private func leaf() -> NSView { NSView(frame: .zero) }

    /// Every internal node holds exactly two children; `leaves` walks in
    /// tree order.
    @Test func splitReplacesLeafWithABinaryNode() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()

        let node = tree.split(leaf: a, orientation: .columns, newLeaf: b)

        #expect(tree.root === node)
        #expect(node.isVertical)
        #expect(node.subviews == [a, b])
        #expect(tree.leaves == [a, b])
    }

    @Test func rowsOrientationIsAHorizontalSplitView() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let node = tree.split(leaf: a, orientation: .rows, newLeaf: leaf())
        #expect(!node.isVertical)
    }

    /// Splitting a nested leaf grows the tree in place: the new node takes
    /// the leaf's slot in its parent, and the root is untouched.
    @Test func nestedSplitKeepsRootAndOrder() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()
        let rootNode = tree.split(leaf: a, orientation: .columns, newLeaf: b)
        let third = leaf()

        let nested = tree.split(leaf: b, orientation: .rows, newLeaf: third)

        #expect(tree.root === rootNode)
        #expect(rootNode.subviews == [a, nested])
        #expect(nested.subviews == [b, third])
        #expect(tree.leaves == [a, b, third])
    }

    /// Closing one child of a two-child node collapses the node into the
    /// surviving sibling — the tree stays binary.
    @Test func closeCollapsesTheParentNode() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()
        tree.split(leaf: a, orientation: .columns, newLeaf: b)

        let surviving = tree.close(leaf: b)

        #expect(surviving === a)
        #expect(tree.root === a)
        #expect(tree.leaves == [a])
    }

    @Test func nestedCloseLiftsTheSiblingIntoTheGrandparent() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()
        let rootNode = tree.split(leaf: a, orientation: .columns, newLeaf: b)
        let third = leaf()
        tree.split(leaf: b, orientation: .rows, newLeaf: third)

        let surviving = tree.close(leaf: third)

        #expect(surviving === b)
        #expect(rootNode.subviews == [a, b])
        #expect(tree.leaves == [a, b])
    }

    @Test(arguments: [true, false], [true, false])
    func nestedClosePreservesOuterDivider(vertical: Bool, splitFirst: Bool) throws {
        let first = leaf(), second = leaf(), third = leaf()
        let tree = SplitTree(root: first)
        let axis: SplitOrientation = vertical ? .columns : .rows
        let outer = try #require(tree.split(leaf: first, orientation: axis, newLeaf: second) as? PaneSplitView)
        outer.frame = NSRect(x: 0, y: 0, width: 1100, height: 1100)
        outer.adjustSubviews()
        outer.setPosition(435, ofDividerAt: 0)
        outer.isUserPositioned = true

        let survivor = splitFirst ? first : second
        let slot = survivor.frame
        let inner = tree.split(leaf: survivor, orientation: axis, newLeaf: third)
        inner.frame = slot
        inner.adjustSubviews()
        inner.setPosition(180, ofDividerAt: 0)
        outer.layoutSubtreeIfNeeded()
        #expect(inner.frame == slot)

        tree.close(leaf: third)
        outer.adjustSubviews()
        outer.layoutSubtreeIfNeeded()
        #expect(survivor.frame == slot)
    }

    @Test(arguments: [
        (true, true, true), (true, true, false),
        (true, false, true), (true, false, false),
        (false, true, true), (false, true, false),
        (false, false, true), (false, false, false),
    ])
    func nestedClosePreservesOuterDividerAcrossAxesAndClosingSide(
        outerVertical: Bool, innerVertical: Bool, closeFirst: Bool
    ) throws {
        let first = leaf(), second = leaf(), third = leaf()
        let tree = SplitTree(root: first)
        let outerAxis: SplitOrientation = outerVertical ? .columns : .rows
        let innerAxis: SplitOrientation = innerVertical ? .columns : .rows
        let outer = try #require(tree.split(leaf: first, orientation: outerAxis, newLeaf: second) as? PaneSplitView)
        outer.frame = NSRect(x: 0, y: 0, width: 1100, height: 1100)
        outer.adjustSubviews()
        outer.setPosition(435, ofDividerAt: 0)
        outer.isUserPositioned = true

        let firstSlot = first.frame
        let secondSlot = second.frame
        let inner = tree.split(leaf: second, orientation: innerAxis, newLeaf: third)
        inner.frame = secondSlot
        inner.adjustSubviews()
        inner.setPosition(180, ofDividerAt: 0)
        outer.layoutSubtreeIfNeeded()

        let closing = closeFirst ? second : third
        let expectedSurvivor = closeFirst ? third : second
        let survivor = try #require(tree.close(leaf: closing))
        outer.adjustSubviews()
        outer.layoutSubtreeIfNeeded()
        #expect(survivor === expectedSurvivor)
        #expect(expectedSurvivor.frame == secondSlot)
        #expect(first.frame == firstSlot)
        #expect(outer.isUserPositioned)
        #expect(tree.leaves == [first, expectedSurvivor])
    }

    @Test func closingTheRootLeafIsRefused() {
        let a = leaf()
        let tree = SplitTree(root: a)
        #expect(tree.close(leaf: a) == nil)
        #expect(tree.root === a)
    }

    /// Focus movement is geometric: the nearest leaf strictly past the
    /// current one along the direction's axis, lateral offset as tie-break.
    /// Frames are set by hand — the split views' own layout is AppKit's,
    /// not the tree's.
    @Test func focusMovementPicksTheNearestLeafInDirection() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()
        let rootNode = tree.split(leaf: a, orientation: .columns, newLeaf: b)
        let third = leaf()
        let nested = tree.split(leaf: b, orientation: .rows, newLeaf: third)
        container.addSubview(rootNode)

        // A fills the left half; B sits over C on the right. AppKit's split
        // views are flipped (y=0 is the visual top), so in the nested
        // split's coordinates B gets the *smaller* y.
        rootNode.frame = container.bounds
        a.frame = NSRect(x: 0, y: 0, width: 200, height: 140)
        nested.frame = NSRect(x: 200, y: 0, width: 200, height: 400)
        b.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        third.frame = NSRect(x: 0, y: 200, width: 200, height: 200)

        #expect(tree.leaf(from: third, direction: .up, inContainer: container) === b)
        #expect(tree.leaf(from: b, direction: .down, inContainer: container) === third)
        // A's center sits in the upper half, so B is nearer than C.
        #expect(tree.leaf(from: a, direction: .right, inContainer: container) === b)
        #expect(tree.leaf(from: b, direction: .left, inContainer: container) === a)
        #expect(tree.leaf(from: a, direction: .left, inContainer: container) == nil)
        #expect(tree.leaf(from: a, direction: .up, inContainer: container) == nil)
    }

    /// A 2×2 split — columns, then each column split into rows, exactly the
    /// shape ⌘D then ⌘⇧D on each half produces — must tile the window
    /// completely once AppKit has laid the split views out: the four leaves
    /// share only the specified gutters, with no extra gap and no overlap
    /// anywhere. A screenshot test alone (`SplitPaneUITests`) can show this
    /// to a person but asserts nothing; this is the geometric check behind
    /// it.
    @Test func twoByTwoSplitTilesTheContainerWithNoGapOrOverlap() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let topLeft = leaf()
        let tree = SplitTree(root: topLeft)
        let topRight = leaf()
        let columns = tree.split(leaf: topLeft, orientation: .columns, newLeaf: topRight)
        let bottomLeft = leaf()
        let leftColumn = tree.split(leaf: topLeft, orientation: .rows, newLeaf: bottomLeft)
        let bottomRight = leaf()
        let rightColumn = tree.split(leaf: topRight, orientation: .rows, newLeaf: bottomRight)

        columns.translatesAutoresizingMaskIntoConstraints = true
        columns.frame = container.bounds
        container.addSubview(columns)
        container.layoutSubtreeIfNeeded()
        // Explicit divider positions, exactly as `SplitViewController` sets
        // them after a split, rather than whatever default AppKit chose.
        columns.setPosition(container.bounds.width / 2, ofDividerAt: 0)
        leftColumn.setPosition(leftColumn.bounds.height / 2, ofDividerAt: 0)
        rightColumn.setPosition(rightColumn.bounds.height / 2, ofDividerAt: 0)
        container.layoutSubtreeIfNeeded()

        let leaves = [topLeft, topRight, bottomLeft, bottomRight]
        let frames = leaves.map { $0.convert($0.bounds, to: container) }

        // No two leaves claim the same pixel — the dividers sit in the gaps
        // between them, never inside a leaf's own frame.
        for i in 0..<frames.count {
            for j in (i + 1)..<frames.count {
                let overlap = frames[i].intersection(frames[j])
                #expect(overlap.isEmpty || overlap.width * overlap.height < 1)
            }
        }

        // Together the four reach every edge of the container — a leaf
        // stranded away from the frame it should touch is exactly the "top
        // border missing" shape this suite exists to catch.
        let union = frames.reduce(NSRect.null) { $0.union($1) }
        #expect(abs(union.minX - container.bounds.minX) < 1)
        #expect(abs(union.minY - container.bounds.minY) < 1)
        #expect(abs(union.maxX - container.bounds.maxX) < 1)
        #expect(abs(union.maxY - container.bounds.maxY) < 1)

        // Their combined area accounts for the whole container save for the
        // three measured gutters — nothing else is unaccounted for.
        let totalLeafArea = frames.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        let containerArea = container.bounds.width * container.bounds.height
        let dividerArea = columns.dividerThickness * columns.bounds.height
            + leftColumn.dividerThickness * leftColumn.bounds.width
            + rightColumn.dividerThickness * rightColumn.bounds.width
        #expect(abs(containerArea - totalLeafArea - dividerArea) < 1)
    }

    /// The window's minimum size is the tree's minimum: along a split's
    /// axis the children add (plus the divider), across it they max.
    @Test func minimumSizeCombinesAlongTheAxisAndMaxesAcrossIt() {
        let a = leaf()
        let tree = SplitTree(root: a)
        let b = leaf()
        let rootNode = tree.split(leaf: a, orientation: .columns, newLeaf: b)
        let third = leaf()
        tree.split(leaf: b, orientation: .rows, newLeaf: third)

        let sizes: [ObjectIdentifier: CGSize] = [
            ObjectIdentifier(a): CGSize(width: 100, height: 50),
            ObjectIdentifier(b): CGSize(width: 80, height: 30),
            ObjectIdentifier(third): CGSize(width: 60, height: 40),
        ]
        let size = tree.minimumSize(
            of: tree.root,
            leafSize: { sizes[ObjectIdentifier($0)] ?? .zero },
            dividerThickness: 1)

        // Right column: 80x30 stacked on 60x40 with a divider → 80x71.
        // Root: 100x50 beside 80x71 with a divider → 181x71.
        #expect(size == CGSize(width: 181, height: 71))
        #expect(rootNode.isVertical)
    }
}
