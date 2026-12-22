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

final class WorkspaceUITests: XCTestCase {
    @MainActor func testPendingCardsReturnTwiceAndStartOnlyTheRequestedPane() throws {
        continueAfterFailure = false
        let stage = try UIFixtures.stage("workspace-recovery")
        let app = UIFixtures.app(stage: stage, runner: Self.self, usingTestTarget: true)
        app.launchEnvironment.removeValue(forKey: "CORTA_RESTORE_WINDOWS")
        defer { app.terminate() }
        let retry = app.buttons["workspace.retry"].firstMatch
        let connect = app.buttons["workspace.connect"].firstMatch
        let preset = app.buttons["workspace.preset"].firstMatch
        for cycle in 0...2 {
            app.launch()
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            XCTAssertTrue(connect.waitForExistence(timeout: 5))
            XCTAssertTrue(preset.waitForExistence(timeout: 5))
            XCTAssertEqual(app.windows.count, 1)
            XCTAssertEqual(app.textViews.count, 0)
            if cycle < 2 {
                app.typeKey("q", modifierFlags: .command)
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
            }
        }

        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = "workspace-pending-actions"
        shot.lifetime = .keepAlways
        add(shot)
        // Walk the four actions in both directions, ending on Retry.
        for _ in 0..<4 { app.typeKey(.tab, modifierFlags: []) }
        for _ in 0..<4 { app.typeKey(.tab, modifierFlags: .shift) }
        XCTAssertEqual(app.textViews.count, 0)
        app.typeKey(.return, modifierFlags: [])
        UIFixtures.requireFixturePrompt(in: app)
        XCTAssertEqual(app.textViews.count, 1)
        XCTAssertFalse(retry.exists)
        connect.click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        XCTAssertFalse(app.checkBoxes["connect-new-window"].exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        XCTAssertTrue(connect.exists)
        let launch = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "offline")).firstMatch
        XCTAssertTrue(launch.waitForExistence(timeout: 5))
        launch.click()
        XCTAssertTrue(retry.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["workspace.chooseFolder"].firstMatch.exists)
        XCTAssertTrue(preset.exists)
        XCTAssertEqual(app.textViews.count, 1)
        XCTAssertEqual(app.windows.count, 1)
    }
}
