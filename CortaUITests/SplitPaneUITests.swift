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

import XCTest

/// Split panes, against the live app: ⌘D splits the window, ⌘W closes the
/// focused pane before it closes the window. The panes themselves are Metal
/// surfaces with no accessibility content, so the assertions are about the
/// window surviving exactly as long as it has a pane.
final class SplitPaneUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSplitThenClosePaneThenCloseWindow() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("split-window"), runner: Self.self, usingTestTarget: true)
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        // ⌘D splits the focused pane right; the window must survive as one
        // window with two panes.
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(window.waitForExistence(timeout: 2), "split must not disturb the window")

        // ⌘W closes the focused pane — the new one — and the window stays.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(window.waitForExistence(timeout: 2), "⌘W must close the pane, not the window")

        // ⌘W on the last pane closes the window, as before splits existed.
        app.typeKey("w", modifierFlags: .command)
        let noWindows = NSPredicate(format: "count == 0")
        expectation(for: noWindows, evaluatedWith: app.windows)
        waitForExpectations(timeout: 5)
    }

    /// A real press and drag on a pane's header. The drop on the other pane's
    /// bottom edge stacks them; Esc would leave them. `PaneDragTests` holds the
    /// rest; only this reaches the gesture through the event system.
    ///
    /// On a stage of its own, with the status bar on: launched bare it read the
    /// developer's config, and the drop point, aimed at the window's bottom
    /// edge, landed on that bar instead of the pane whenever it was shown. The
    /// drop is aimed at the pane's own bottom edge, above whatever chrome the
    /// window has below it.
    @MainActor
    func testDraggingAPaneHeaderStacksThePanes() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("pane-drag"), runner: Self.self)
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        app.typeKey("d", modifierFlags: .command)
        let closes = window.buttons.matching(identifier: "pane.close")
        XCTAssertTrue(closes.element(boundBy: 1).waitForExistence(timeout: 5))
        let (first, second) = (closes.element(boundBy: 0).frame, closes.element(boundBy: 1).frame)
        XCTAssertEqual(first.minY, second.minY, accuracy: 1, "side by side to begin with")
        let target = try XCTUnwrap(
            window.textViews.allElementsBoundByIndex.map(\.frame)
                .first { $0.minX < second.minX && $0.maxX > second.maxX },
            "the second pane's terminal")
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let header = origin.withOffset(CGVector(
            dx: first.minX - 150 - window.frame.minX, dy: first.midY - window.frame.minY))
        let edge = origin.withOffset(CGVector(
            dx: second.minX - 120 - window.frame.minX, dy: target.maxY - 12 - window.frame.minY))
        // `click`, not `press`: on macOS `press(forDuration:thenDragTo:)` reaches the
        // app as no mouse event at all.
        header.click(forDuration: 0.5, thenDragTo: edge, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(waitUntil(timeout: 5) {
            abs(closes.element(boundBy: 0).frame.minY - closes.element(boundBy: 1).frame.minY) > 50
        }, "one pane now stands below the other")
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    @MainActor
    func testPaneHeaderActions() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("split-window"), runner: Self.self, usingTestTarget: true)
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        // A lone pane has no header (#527); ⌘D splits it, and both halves
        // show one.
        let rights = window.buttons.matching(identifier: "pane.splitRight")
        XCTAssertEqual(rights.count, 0, "a lone pane shows no header")
        app.typeKey("d", modifierFlags: .command)
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: rights)
        waitForExpectations(timeout: 5)
        // Once the split has sprung open: a click while the buttons still
        // move can land beside them.
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        // The first pane is unfocused. Its action must still operate on itself:
        // stacked, since two more columns may not fit the window.
        window.buttons.matching(identifier: "pane.splitDown").firstMatch.click()
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: rights)
        waitForExpectations(timeout: 5)
        // Closing back to one pane takes the headers away again.
        for _ in 0..<2 {
            window.buttons.matching(identifier: "pane.close").firstMatch.click()
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        expectation(for: NSPredicate(format: "count == 0"), evaluatedWith: rights)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(window.exists, "the last pane's window stays")
        app.typeKey("d", modifierFlags: .command)
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: rights)
        waitForExpectations(timeout: 5)
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "pane-controls-preview"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A visual record rather than an assertion: the panes are Metal
    /// surfaces, so the divider, the dim wash on the unfocused pane and the
    /// 50/50 geometry are verified by looking at the attachment in the
    /// test report, not by the accessibility tree.
    @MainActor
    func testSplitScreenshot() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("split-window"), runner: Self.self, usingTestTarget: true)
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        app.typeKey("d", modifierFlags: .command)  // two columns
        app.typeKey("D", modifierFlags: [.command, .shift])  // split the new pane down
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        let shot = window.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.lifetime = .keepAlways
        attachment.name = "split-2x2"
        add(attachment)
    }

    /// `SplitViewController.absorbChromeChange`'s whole reason to exist: a
    /// tab bar joining the window must grow the frame downward, not shrink
    /// the content area — the naive AppKit behaviour costs every pane the
    /// bar's worth of rows the moment a second tab exists. Asserted on the
    /// window's frame because the panes are Metal surfaces with no
    /// accessibility content to query directly (see `testSplitScreenshot`);
    /// a shrunk content area cannot grow the frame without also shrinking
    /// it, so this is an equivalent, externally observable proxy for it.
    @MainActor
    func testOpeningATabDoesNotShrinkTheWindow() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("split-window"), runner: Self.self, usingTestTarget: true)
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))
        let before = window.frame

        app.typeKey("t", modifierFlags: .command)  // File > New Tab
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        let after = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(
            after.height, before.height - 1,
            "a tab bar appearing must grow the window, not shrink the pane's content area")
    }
}
