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

/// Settings, against the live app: the settings page opens from
/// the menu bar, and the theme and appearance lists are where a user would
/// look for them.
final class SettingsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testSettingsSearchFocus() throws {
        let previous = LatinInputSource.select()
        addTeardownBlock { LatinInputSource.restore(previous) }
        let app = UIFixtures.app(stage: try UIFixtures.stage("settings-menu"), runner: Self.self, usingTestTarget: true)
        app.launch()
        defer { app.terminate() }
        UIFixtures.requireFixturePrompt(in: app)
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["Corta.Settings"]
        let search = settings.textFields["settings-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        expectFocus(search)
        keep(settings, "initial-search")
        settings.typeText("font")
        XCTAssertEqual(search.value as? String, "font")
        XCTAssertTrue(settings.outlines.buttons["Appearance › Font"].waitForExistence(timeout: 3))
        keep(settings, "search-with-clear")
        // Double-click the word and replace the selection through the editor.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 10, dy: 0)).doubleClick()
        settings.typeText("size")
        XCTAssertEqual(search.value as? String, "size")
        settings.buttons["Clear search"].click()
        XCTAssertEqual(search.value as? String, "")

        checkFocusTransfers(in: settings, search: search)
        settings.typeText("font")
        settings.typeKey(.downArrow, modifierFlags: [])
        settings.typeKey(.upArrow, modifierFlags: [])
        settings.typeKey(.return, modifierFlags: [])
        expectation(for: NSPredicate(format: "title == 'Appearance'"), evaluatedWith: settings)
        waitForExpectations(timeout: 3)
        settings.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(search.value as? String, "")
    }

    @MainActor
    private func checkFocusTransfers(in settings: XCUIElement, search: XCUIElement) {
        let shortcuts = settings.settingsCategory("Shortcuts")
        XCTAssertEqual(shortcuts.frame.minX - settings.frame.minX, 12, accuracy: 1)
        // With the query cleared, the text field ends at the capsule's 10 pt padding.
        XCTAssertEqual(shortcuts.frame.maxX - search.frame.maxX, 10, accuracy: 1)
        // The new outer strip must participate in clicks as well as highlighting.
        shortcuts.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 2, dy: 0)).click()
        expectFocus(search, false)
        let detail = settings.textFields["shortcuts-search"]
        XCTAssertTrue(detail.waitForExistence(timeout: 3))
        detail.click()
        expectFocus(detail)
        keep(settings, "detail-focus")
        // The magnifier is outside the text field's accessibility frame.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -14, dy: 0)).click()
        expectFocus(search)
        settings.typeKey(.tab, modifierFlags: [])
        expectFocus(search, false)
        settings.typeKey(.tab, modifierFlags: .shift)
        expectFocus(search)
        keep(settings, "backtab-search")
        detail.click()
        search.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 5, dy: 0)).click()
        expectFocus(search)
        detail.click()
        search.click()
        expectFocus(search)
    }

    @MainActor
    private func expectFocus(_ field: XCUIElement, _ focused: Bool = true) {
        expectation(for: NSPredicate(format: "hasKeyboardFocus == %@", NSNumber(value: focused)), evaluatedWith: field)
        waitForExpectations(timeout: 3)
    }

    @MainActor
    private func keep(_ window: XCUIElement, _ name: String) {
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testSettingsPageOpensFromTheAppMenu() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("settings-menu"), runner: Self.self, usingTestTarget: true)
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))

        let appMenu = app.menuBars.firstMatch.menuBarItems.element(boundBy: 1)
        appMenu.click()
        let item = appMenu.menuItems["Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.click()

        // Found by identifier: the window is named after the selected page.
        let settings = app.windows["Corta.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "the settings page must open")
        // A sidebar of categories (an outline), the System Settings layout
        // that replaced the three-tab `TabView` once General outgrew a tab.
        let sidebar = settings.outlines.firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 3), "the settings page must have a sidebar")
        for category in [
            "General", "Appearance", "Themes", "Terminal", "Keyboard & Mouse", "Shortcuts",
            "Connections", "Privacy & Security",
        ] {
            XCTAssertTrue(
                sidebar.buttons[category].waitForExistence(timeout: 3),
                "the \(category) category must exist")
        }

        // The appearance choices are compact visual cards. Themes have a
        // separate sidebar destination, while typography remains here.
        sidebar.buttons["Appearance"].click()
        XCTAssertTrue(
            settings.descendants(matching: .any)["Color Scheme"].waitForExistence(timeout: 3),
            "the Appearance pane must show the color-scheme choices")

        // Terminal: the bell is a pop-up-style picker, the search defaults
        // are switches, scrollback is a field.
        sidebar.buttons["Terminal"].click()
        XCTAssertTrue(settings.switches.firstMatch.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(settings.popUpButtons.count, 1)
        XCTAssertGreaterThanOrEqual(settings.switches.count, 2)

        // Keyboard & Mouse: link activation and the mouse-override modifier
        // are pickers.
        sidebar.buttons["Keyboard & Mouse"].click()
        XCTAssertTrue(settings.popUpButtons.firstMatch.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(settings.popUpButtons.count, 2)

        // A clicked row leaves the arrow keys walking the list.
        sidebar.buttons["General"].click()
        XCTAssertEqual(settings.title, "General")
        settings.typeKey(.downArrow, modifierFlags: [])
        let moved = NSPredicate(format: "title == %@", "Appearance")
        wait(for: [expectation(for: moved, evaluatedWith: settings)], timeout: 3)
    }

    /// The theme and appearance choices live under View — where "what the
    /// window looks like" belongs — in one Theme submenu, and there is
    /// exactly one "Settings…" entry in the whole menu bar, the one macOS
    /// puts in the app menu.
    @MainActor
    func testThemeAndAppearanceAreListedUnderView() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("settings-menu"), runner: Self.self, usingTestTarget: true)
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))

        XCTAssertFalse(
            app.menuBars.firstMatch.menuBarItems["Settings"].exists,
            "the second Settings entry must be gone")

        let viewMenu = app.menuBars.firstMatch.menuBarItems["View"]
        XCTAssertTrue(viewMenu.exists)
        viewMenu.click()
        XCTAssertFalse(
            viewMenu.menuItems["Appearance"].exists,
            "appearance is a row in the Theme submenu, not a second submenu")
        viewMenu.menuItems["Theme"].click()
        // The appearance choice heads the same submenu — one place for the
        // whole light-or-dark-and-which-theme decision.
        for appearance in ["Follow System", "Light", "Dark"] {
            XCTAssertTrue(
                viewMenu.menuItems[appearance].waitForExistence(timeout: 3),
                "\(appearance) must be a row in the Theme submenu")
        }
        // One offered theme (`Theme.builtIn`). The others stay defined and
        // resolvable by name for a config file that asks for them; they are
        // not recommended from the menu.
        XCTAssertTrue(viewMenu.menuItems["Corta"].exists, "the built-in theme must be listed")
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
    }
}
