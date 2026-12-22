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

/// These cases use only the launcher's disposable folders and zshrc.
/// They need an interactive desktop, like the other UI-plan checks.
final class WorkspaceNavigationUITests: XCTestCase {
    @MainActor private func launch(_ name: String) throws -> XCUIApplication {
        continueAfterFailure = false
        let previous = LatinInputSource.select()
        addTeardownBlock { LatinInputSource.restore(previous) }
        let stage = try UIFixtures.stage(name)
        let app = UIFixtures.app(stage: stage, runner: Self.self, usingTestTarget: true)
        app.launch()
        return app
    }

    @MainActor private func save(_ name: String, in app: XCUIApplication) {
        let field = app.textFields["workspace.name"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText(name)
        let menu = app.descendants(matching: .any).matching(identifier: "workspace.chooseStart").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertTrue(menu.label.contains("Pane 1"))
        let save = app.buttons["workspace.save"].firstMatch
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: save)
        waitForExpectations(timeout: 8)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
    }

    @MainActor func testSaveUpdateSaveAsAndCancelRemoval() throws {
        let app = try launch("workspace-edit")
        defer { app.terminate() }
        UIFixtures.requireFixturePrompt(in: app)
        let control = app.buttons["workspace.switch"].firstMatch
        XCTAssertTrue(control.exists)
        XCTAssertEqual(control.label, "Workspaces")
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["Save Current Window as Workspace…"].click()
        save("Dev", in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertTrue(control.label.contains("Dev"))
        control.click()
        let footer = app.buttons["workspace.review"].firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        XCTAssertTrue(footer.label.contains("Dev"))
        footer.click()
        let update = app.buttons["workspace.save"].firstMatch
        XCTAssertTrue(update.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: update)
        waitForExpectations(timeout: 8)
        update.click()
        XCTAssertTrue(update.waitForNonExistence(timeout: 6))
        app.menuBars.menuBarItems["File"].click()
        app.menuBars.menuItems["Save Current Layout As…"].click()
        save("Search", in: app)
        XCTAssertTrue(control.label.contains("Search"))
        control.click()
        let search = app.searchFields["workspace.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeText("Dev")
        app.typeKey(.delete, modifierFlags: .command)
        XCTAssertTrue(app.buttons["Remove"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["Remove"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Dev,'")).firstMatch.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 4))
        XCTAssertEqual(app.windows.count, 1)
    }

    @MainActor private func open(_ name: String, in app: XCUIApplication, palette: Bool) -> XCUIElement {
        app.typeKey("p", modifierFlags: palette ? [.command, .shift] : [.command, .option])
        if palette {
            XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        } else {
            XCTAssertTrue(app.searchFields["workspace.search"].firstMatch.waitForExistence(timeout: 5))
        }
        app.typeText(name)
        app.typeKey(.return, modifierFlags: [])
        let title = NSPredicate(format: "title BEGINSWITH %@", name + " — ")
        let window = app.windows.matching(title).firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        return window
    }

    @MainActor func testTwoFourPaneProjectsSwitchTenTimesWithoutSpawningOrMisdirectingInput() throws {
        let app = try launch("workspace-switch")
        defer { app.terminate() }
        UIFixtures.requireFixturePrompt(in: app)
        app.typeKey("p", modifierFlags: [.command, .option])
        let search = app.searchFields["workspace.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // All layouts are closed. An empty Return cannot start one.
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(search.exists)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        let dev = open("Dev", in: app, palette: false)
        let other = open("Search", in: app, palette: true)
        for window in [dev, other] {
            XCTAssertEqual(window.tabGroups["tab-strip"].radioButtons.count, 2)
            XCTAssertTrue(window.buttons["workspace.switch"].firstMatch.exists)
        }
        for turn in 1...10 {
            for (index, window) in [dev, other].enumerated() {
                app.typeKey("b", modifierFlags: [.command, .option])
                let token = "round\(turn)target\(index)"
                app.typeText(token)
                let containing = window.textViews.matching(NSPredicate(format: "value CONTAINS %@", token)).firstMatch
                XCTAssertTrue(containing.waitForExistence(timeout: 4))
                app.typeKey("u", modifierFlags: .control)
                XCTAssertEqual(app.windows.count, 3)
            }
        }
        let shot = XCTAttachment(screenshot: other.screenshot())
        shot.name = "workspace-search-after-ten-round-trips"
        shot.lifetime = .keepAlways
        add(shot)
        checkSelectionAndDetails(in: app)
    }

    @MainActor private func checkSelectionAndDetails(in app: XCUIApplication) {
        app.typeKey("p", modifierFlags: [.option, .command])
        let field = app.searchFields["workspace.search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workspace.row.'"))
        let previous = rows.matching(NSPredicate(format: "label BEGINSWITH 'Dev,'")).firstMatch
        let current = rows.matching(NSPredicate(format: "label BEGINSWITH 'Search,'")).firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(previous.isSelected)
        XCTAssertFalse(current.isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        expectation(for: NSPredicate(format: "selected == true"), evaluatedWith: current)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(previous.isSelected)
        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeText("Dev")
        XCTAssertEqual(field.value as? String, "Dev")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }
}
