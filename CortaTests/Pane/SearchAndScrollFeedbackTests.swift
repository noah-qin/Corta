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
import Testing

@testable import Corta

/// The four things scrollback search and the scrollback viewport were
/// not telling the user.
struct SearchStabilityTests {
    private static func ranges(atRows rows: [Int]) -> [SelectionRange] {
        rows.map {
            SelectionRange(
                anchor: SelectionPoint(row: $0, column: 0),
                head: SelectionPoint(row: $0, column: 3))
        }
    }

    /// **The defect this closes.** A match list is recomputed every time the
    /// child prints, and document rows are measured backwards from the live
    /// screen — so "match 7 of 12" is a different piece of text one line of
    /// output later. Keeping the *index* moved the highlight and the viewport
    /// somewhere else on every output batch; keeping the absolute row keeps
    /// the text.
    @Test("the current match survives output that renumbers every match")
    func currentMatchFollowsItsText() throws {
        // Three matches at absolute rows 100, 140, 180 with 200 lines pushed.
        let before = Self.ranges(atRows: [-100, -60, -20])
        let anchor = SelectionPoint(row: 140, column: 0)  // the middle one
        #expect(
            PaneSearch.index(closestTo: anchor, in: before, totalPushed: 200) == 1)

        // Ten lines of output later every document row has shifted by ten and
        // a new match has appeared *above* the others, so the index would now
        // name the wrong one.
        let after = Self.ranges(atRows: [-110, -70, -30, -5])
        #expect(
            PaneSearch.index(closestTo: anchor, in: after, totalPushed: 210) == 1)
        // The naive answer — keep the number — would have been match 1 in a
        // list where the text at index 1 is a different line.
        #expect(after[1].start.row == -70)
        #expect(210 + after[1].start.row == anchor.row)
    }

    /// The anchored line can be evicted from the scrollback or overwritten by
    /// the program. Landing on the nearest surviving match is what a person
    /// reading down a log expects; losing the place entirely is not.
    @Test("a vanished anchor lands on the nearest match")
    func nearestWhenTheAnchorIsGone() {
        let matches = Self.ranges(atRows: [-100, -50, -10])
        #expect(PaneSearch.index(closestTo: .init(row: 1000 - 52, column: 0), in: matches, totalPushed: 1000) == 1)
        #expect(PaneSearch.index(closestTo: .init(row: 1000 - 9, column: 0), in: matches, totalPushed: 1000) == 2)
    }

    /// With no anchor the newest match wins, which is where a fresh search
    /// should start in a terminal — the bottom is the present.
    @Test("no anchor starts at the newest match")
    func noAnchorStartsAtTheEnd() {
        let matches = Self.ranges(atRows: [-100, -50, -10])
        #expect(PaneSearch.index(closestTo: nil, in: matches, totalPushed: 0) == 2)
        #expect(PaneSearch.index(closestTo: .init(row: 5, column: 0), in: [], totalPushed: 0) == nil)
    }

    @Test func rewrittenOrEvictedCellUsesRowThenColumnThenDocumentOrder() {
        let anchor = SelectionPoint(row: 10, column: 8)
        func nearest(_ cells: [(Int, Int)]) -> Int? {
            let matches = cells.map { row, column in
                let point = SelectionPoint(row: row, column: column)
                return SelectionRange(start: point, end: point)
            }
            return PaneSearch.index(closestTo: anchor, in: matches, totalPushed: 12)
        }
        #expect(nearest([(-3, 8), (-2, 0), (-2, 11)]) == 2)
        #expect(nearest([(-1, 0), (-1, 10), (0, 8)]) == 1)
        #expect(nearest([(-3, 6), (-1, 10)]) == 0)
    }

    // MARK: - Case sensitivity

    /// The core already took the flag; nothing in the UI ever set it. Both
    /// directions are asserted here so "the toggle is wired" is a fact, not
    /// an intention.
    @Test("case sensitivity changes what matches")
    func caseSensitivitySelectsDifferentMatches() {
        var terminal = Terminal(rows: 8, columns: 40, scrollbackLimit: 50)
        terminal.feed(Array("Error: one\r\nerror: two\r\nERROR: three\r\n".utf8))
        let grid = terminal.grid
        #expect(Search.find("error", in: grid, caseSensitive: false).count == 3)
        #expect(Search.find("error", in: grid, caseSensitive: true).count == 1)
        #expect(Search.find("Error", in: grid, caseSensitive: true).count == 1)
    }

    @Test("the setting round-trips through the config file")
    func caseSensitivityIsAConfigKey() {
        let (parsed, unknown) = Configuration.parse("search-case-sensitive = true")
        #expect(unknown.isEmpty)
        #expect(parsed.searchCaseSensitive)
        #expect(parsed.serialized().contains("search-case-sensitive = true"))
        // Off by default: a person searching a log for `error` wants `ERROR`.
        #expect(!Configuration().searchCaseSensitive)
    }
}

@MainActor
struct ScrollAnchorTests {
    @Test func followsTheSameLineUntilItIsEvicted() {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 5)
        terminal.feed(Array("0\r\n1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7".utf8))
        let pane = TerminalPaneViewController()
        pane.scrollOffset = 2
        pane.scrollAnchorTotalPushed = terminal.grid.scrollback.totalPushed

        let steps = [("\r\n8\r\n9", 4, "2"), ("\r\n10\r\n11\r\n12", 5, "4"), ("\r\n13", 5, "5")]
        for (lines, expectedOffset, first) in steps {
            terminal.feed(Array(lines.utf8))
            pane.updateScrollAnchor(for: terminal.grid, hasOutput: true)
            #expect(pane.scrollOffset == expectedOffset)
            #expect(pane.scrollAnchorTotalPushed == terminal.grid.scrollback.totalPushed)
            let snapshot = TerminalAccessibilitySnapshot(
                grid: terminal.grid, selection: nil, scrollOffset: pane.scrollOffset)
            #expect(snapshot.text.hasPrefix(first + "\n"))
        }
    }

    @Test func clearingHistoryReturnsToLiveOutputEvenWithoutAnotherPush() {
        var terminal = Terminal(rows: 4, columns: 20, scrollbackLimit: 5)
        terminal.feed(Array("0\r\n1\r\n2\r\n3\r\n4".utf8))
        let pane = TerminalPaneViewController()
        pane.scrollOffset = 1
        pane.scrollAnchorTotalPushed = terminal.grid.scrollback.totalPushed
        terminal.grid.clearScrollback()
        pane.updateScrollAnchor(for: terminal.grid, hasOutput: false)
        #expect(pane.scrollOffset == 0)
        #expect(pane.scrollAnchorTotalPushed == nil)
        terminal.feed(Array("\r\n5".utf8))
        pane.updateScrollAnchor(for: terminal.grid, hasOutput: true)
        #expect(pane.scrollOffset == 0)
        #expect(pane.scrollAnchorTotalPushed == nil)
    }
}

/// The scroll-position pill: what it says, and that it says it in words.
@MainActor
struct ScrollPositionIndicatorTests {
    @Test("it says how far back the viewport is") func reportsDistance() throws {
        let indicator = ScrollPositionIndicator()
        indicator.update(linesBack: 12340, hasNewOutput: false)
        let label = try #require(indicator.accessibilityLabel())
        #expect(label.contains(ScrollPositionIndicator.formatted(12340)))
        #expect(!indicator.hasNewOutput)
    }

    /// New output changes the **words**, not only the tint — a colour-only
    /// signal is no signal to a reader who cannot separate the two colours,
    /// the same rule the failure panel follows.
    @Test("new output changes the words, not only the colour") func reportsNewOutput() throws {
        let indicator = ScrollPositionIndicator()
        indicator.update(linesBack: 40, hasNewOutput: false)
        let resting = try #require(indicator.accessibilityLabel())
        indicator.update(linesBack: 40, hasNewOutput: true)
        let alerted = try #require(indicator.accessibilityLabel())
        #expect(resting != alerted)
        #expect(alerted.contains(L10n.text("scrollback.newOutput")))
        #expect(indicator.hasNewOutput)
    }

    /// It is a button, and it says what pressing it does — the affordance is
    /// the whole point, so it has to be reachable without a pointer.
    @Test("it is a button that returns to the bottom") func actsAsAButton() {
        let indicator = ScrollPositionIndicator()
        var returned = false
        indicator.onReturnToBottom = { returned = true }
        indicator.update(linesBack: 5, hasNewOutput: false)
        #expect(indicator.accessibilityRole() == .button)
        #expect(indicator.accessibilityLabel()?.contains(
            L10n.text("scrollback.returnToBottom")) == true)
        #expect(indicator.accessibilityPerformPress())
        #expect(returned)
    }

    @Test("large counts are grouped for reading") func groupsDigits() {
        #expect(ScrollPositionIndicator.formatted(999) == "999")
        #expect(ScrollPositionIndicator.formatted(12340).contains(","))
    }
}

/// The pill driven by real scroll events on a real pane, rather than by
/// setting `scrollOffset` directly.
///
/// The earlier record said the appearance "was not driven by a real
/// trackpad". A trackpad cannot be attached from here, but the events one
/// produces can: `scrollWheel` is the same entry point AppKit calls, and the
/// pane, its session and its renderer are all real. What is closed is the
/// path from a gesture to the pill; what remains open is what the hardware
/// emits, which is `NSEvent`'s business and not Corta's.
@MainActor
@Suite(.serialized, .enabled(if: MetalRenderTarget.supportsMetal4, MetalRenderTarget.metal4Requirement))
struct ScrollIndicatorIntegrationTests {
    private func makePane() -> TerminalPaneViewController {
        let pane = TerminalPaneViewController()
        _ = pane.view
        pane.view.setFrameSize(CGSize(width: 800, height: 400))
        pane.view.layoutSubtreeIfNeeded()
        return pane
    }

    /// A wheel notch, built the way `TerminalViewScrollTests` builds one —
    /// through `CGEvent`, which is where a real device's event comes from.
    private static func wheel(lines: Int32) -> NSEvent {
        let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
            wheel1: lines, wheel2: 0, wheel3: 0)!
        // AppKit turns a Shift-modified wheel notch into horizontal motion.
        cgEvent.flags = []
        return NSEvent(cgEvent: cgEvent)!
    }

    /// Fills the pane's scrollback with output from its **own child**, so the
    /// history the pill counts is real history. Returns whether enough
    /// arrived before the deadline.
    @discardableResult
    private func fill(_ pane: TerminalPaneViewController, atLeast lines: Int) -> Bool {
        guard let session = pane.session else { return false }
        session.write(Array("printf 'scrollback %s\\n' $(seq 1 400)\n".utf8))
        let deadline = SuspendingClock.now + .seconds(15 * testTimeoutScale)
        while session.snapshot().scrollback.count < lines, SuspendingClock.now < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return session.snapshot().scrollback.count >= lines
    }

    @Test func scrollingUpShowsThePillAndReturningHidesIt() throws {
        let pane = makePane()
        defer { pane.teardown() }
        try #require(pane.isOperable)
        try #require(fill(pane, atLeast: 60), "the child produced no scrollback")

        #expect(pane.pointer.scrollPositionIndicator == nil, "nothing to say at the bottom")

        pane.terminalView?.scrollWheel(with: Self.wheel(lines: 12))
        #expect(pane.scrollOffset > 0)
        let pill = try #require(pane.pointer.scrollPositionIndicator)
        #expect(pill.superview === pane.terminalView)
        #expect(pill.accessibilityLabel()?.isEmpty == false)

        // The affordance itself: pressing it goes back, and the pill goes.
        #expect(pill.accessibilityPerformPress())
        #expect(pane.scrollOffset == 0)
        #expect(pane.pointer.scrollPositionIndicator == nil)
    }

    /// Output arriving while scrolled changes the pill's words — the fact a
    /// person who scrolled up to wait is waiting for.
    @Test func outputWhileScrolledChangesTheWording() throws {
        let pane = makePane()
        defer { pane.teardown() }
        try #require(pane.isOperable)
        try #require(fill(pane, atLeast: 60), "the child produced no scrollback")

        pane.terminalView?.scrollWheel(with: Self.wheel(lines: 12))
        let pill = try #require(pane.pointer.scrollPositionIndicator)
        let resting = try #require(pill.accessibilityLabel())
        #expect(!pill.hasNewOutput)

        pane.sawOutputWhileScrolled = true
        pane.pointer.updateScrollPositionIndicator()
        let alerted = try #require(pill.accessibilityLabel())
        #expect(pill.hasNewOutput)
        #expect(alerted != resting)

        // Returning to the bottom clears the state, so the next scroll does
        // not still claim there is new output below.
        pane.pointer.scroll(.toBottom)
        #expect(!pane.sawOutputWhileScrolled)
    }

    /// **The defect this closes.** `scrollOffset` is "lines above the
    /// live bottom" — so if it stayed numerically fixed while the child kept
    /// printing, the *document position* it pointed at would silently drift
    /// forward: a person mid-read on some history would find the text under
    /// their eyes replaced by later lines, one output batch at a time,
    /// without ever having scrolled. `prepareFrame` now shifts `scrollOffset`
    /// by the same growth in `scrollbackTotalPushed` on every output batch
    /// while scrolled away, keeping it pointed at the same absolute row.
    @Test func scrolledOffsetStaysAnchoredAsOutputArrives() throws {
        let pane = makePane()
        defer { pane.teardown() }
        try #require(pane.isOperable)
        try #require(fill(pane, atLeast: 60), "the child produced no scrollback")
        let session = try #require(pane.session)

        pane.terminalView?.scrollWheel(with: Self.wheel(lines: 12))
        let offsetBefore = try #require(pane.scrollOffset > 0 ? pane.scrollOffset : nil)
        // The total the offset was set against, recorded by `scrollOffset`
        // itself at the moment of the scroll — not a read taken afterwards.
        // `fill` returns once 60 lines have arrived, while its `printf` is
        // still writing the rest of its 400; any of those that land between
        // the scroll and a later read would be counted here but not in the
        // offset, and the anchor would look off by exactly that many rows.
        let totalBefore = try #require(pane.scrollAnchorTotalPushed)

        session.write(Array("printf 'more %s\\n' $(seq 1 20)\n".utf8))
        // Wait only for output to *arrive*. Waiting for it to stop is what
        // made this flake twice: the child keeps printing — the prompt, a
        // late flush — and a quiet half second is not proof the stream has
        // ended on a loaded machine. A total sampled before the frame was
        // then smaller than the shift `prepareFrame` correctly applied for
        // everything that had arrived by the time it ran, and the run that
        // caught this reported 95 against an expected 33.
        let deadline = SuspendingClock.now + .seconds(15 * testTimeoutScale)
        while SuspendingClock.now < deadline, session.scrollbackTotalPushed == totalBefore {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        try #require(
            session.scrollbackTotalPushed > totalBefore, "the child produced no further output")

        // What `prepareFrame` guarantees is that the offset keeps pointing
        // at the same absolute document row — `scrollbackTotalPushed -
        // scrollOffset` — however much arrived, which is the assertion
        // below rearranged so that it no longer depends on knowing when the
        // child stopped. Read the total either side of the frame and retry
        // if the child printed across it; then the offset is the shift for
        // exactly that total.
        //
        // `shouldRenderFrame` stands in for a vsync tick: nothing here is
        // attached to a live display link, so `prepareFrame` (where the
        // shift happens) needs the direct call `FrameScheduler` would
        // otherwise make.
        var anchorAfter: Int?
        for _ in 0..<200 {
            let total = session.scrollbackTotalPushed
            _ = pane.terminalView?.shouldRenderFrame?()
            let offset = pane.scrollOffset
            if session.scrollbackTotalPushed == total {
                anchorAfter = total - offset
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let anchor = try #require(
            anchorAfter, "the child never paused long enough to read a total and an offset together")
        #expect(anchor == totalBefore - offsetBefore)
    }

    /// **The defect this closes.** Typing while scrolled away from the
    /// bottom went to the child exactly as it should — but the viewport
    /// stayed put, so what the user typed landed on a live screen they
    /// could not see, behind whatever history they had scrolled to. Every
    /// comparable terminal returns to the bottom on a keystroke; Corta did
    /// not.
    @Test func typingWhileScrolledReturnsToTheBottom() throws {
        let pane = makePane()
        defer { pane.teardown() }
        try #require(pane.isOperable)
        try #require(fill(pane, atLeast: 60), "the child produced no scrollback")

        pane.terminalView?.scrollWheel(with: Self.wheel(lines: 12))
        try #require(pane.scrollOffset > 0)

        pane.terminalView?.onKeyBytes?(Array("a".utf8))
        #expect(pane.scrollOffset == 0)
    }

    /// The same defect, exercised at the shared helper both the key and
    /// paste paths call — proven once here rather than through the real
    /// system pasteboard, which the project's tests otherwise avoid
    /// touching.
    @Test func returnToBottomOnInputOnlyActsWhenScrolled() throws {
        let pane = makePane()
        defer { pane.teardown() }
        try #require(pane.isOperable)
        try #require(fill(pane, atLeast: 60), "the child produced no scrollback")

        // Already at the bottom: a no-op, not an assertion failure waiting
        // to happen if this ever grew a side effect beyond `scrollOffset`.
        pane.pointer.returnToBottomOnInput()
        #expect(pane.scrollOffset == 0)

        pane.terminalView?.scrollWheel(with: Self.wheel(lines: 12))
        try #require(pane.scrollOffset > 0)
        pane.pointer.returnToBottomOnInput()
        #expect(pane.scrollOffset == 0)
    }
}
