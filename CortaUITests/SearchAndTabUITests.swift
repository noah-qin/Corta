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

/// Search and tabs, against the live app: ⌘F opens the search bar and Esc
/// closes it; ⌘T adds a tab to the window's own strip (D30).
final class SearchAndTabUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// The second process must load the first process's pipeline archive
    /// and still produce a live terminal, rather than just construct a GPU
    /// backend in the unit-test host.
    @MainActor
    func testPipelineArchiveSupportsColdAndWarmLaunches() throws {
        let stage = try UIFixtures.stage("measurement")
        let app = UIFixtures.app(stage: stage, runner: Self.self, usingTestTarget: true)
        defer { app.terminate() }
        let archive = stage.appendingPathComponent("Caches/QuadPipelines.metallib-archive")
        for launch in ["cold", "warm"] {
            app.launch()
            let window = app.windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 10))
            let terminal = window.textViews.firstMatch
            XCTAssertTrue(terminal.waitForExistence(timeout: 5))
            let prompt = NSPredicate { element, _ in
                ((element as? XCUIElement)?.value as? String)?.contains("demo ❯") == true
            }
            expectation(for: prompt, evaluatedWith: terminal)
            waitForExpectations(timeout: 10)
            XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
            let shot = XCTAttachment(screenshot: window.screenshot())
            shot.name = "pipeline-archive-\(launch)-launch"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    @MainActor
    func testCommandFOpensTheSearchBarAndEscapeClosesIt() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("measurement"), runner: Self.self, usingTestTarget: true)
        defer { app.terminate() }
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        app.typeKey("f", modifierFlags: .command)
        let searchField = window.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 3), "⌘F must show the search bar")

        // A query that cannot match: the bar reports it rather than hanging.
        searchField.typeText("zzz-no-such-string")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(
            searchField.waitForExistence(timeout: 2), "Esc must dismiss the search bar")
    }

    @MainActor
    func testCommandTOpensATab() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("measurement"), runner: Self.self, usingTestTarget: true)
        defer { app.terminate() }
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5))

        app.typeKey("t", modifierFlags: .command)

        // The strip lists its tabs as radio buttons; the window count stays
        // 1 because the new session is a tab, not a window.
        let strip = window.tabGroups["tab-strip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 5), "the strip is in the titlebar row")
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: strip.radioButtons)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.windows.count, 1)

        // One "+", the toolbar's: the strip has none of its own.
        let plus = window.buttons.matching(
            NSPredicate(format: "label ==[c] 'New Tab' OR title ==[c] 'New Tab'"))
        XCTAssertEqual(plus.count, 1, "toolbar and tab bar both show a +: \(plus.debugDescription)")
    }

    /// A ⌘T never changes the window's frame: the strip is in the titlebar
    /// row from the window's birth (D30), so no bar appears and no chrome
    /// height is taken from, or added to, the frame.
    @MainActor
    func testTabsDoNotShrinkTheWindow() throws {
        let app = UIFixtures.app(stage: try UIFixtures.stage("measurement"), runner: Self.self, usingTestTarget: true)
        defer { app.terminate() }
        // Session restore would otherwise carry the previous
        // test's windows into this one; the suite asserts window counts.
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let beforeAnyTab = window.frame

        let withTabBar = beforeAnyTab

        for tab in 2...4 {
            app.typeKey("t", modifierFlags: .command)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            let frame = app.windows.firstMatch.frame
            XCTAssertEqual(
                frame.height, withTabBar.height, accuracy: 1,
                "tab \(tab) resized the window: \(frame) vs \(withTabBar)")
            XCTAssertEqual(
                frame.width, withTabBar.width, accuracy: 1,
                "tab \(tab) resized the window: \(frame) vs \(withTabBar)")
        }
    }
    /// Reproduces #213 with isolated configuration and deterministic output.
    /// Screenshots cover the titlebar, which offscreen Metal tests cannot see.
    @MainActor
    func testFeedbackAppearanceTabsAndFontSize() throws {
        let previousInput = LatinInputSource.select()
        // XCTest teardown also runs when a fail-fast assertion aborts the
        // test before Swift's normal scope cleanup.
        addTeardownBlock { LatinInputSource.restore(previousInput) }
        guard let externalStage = ProcessInfo.processInfo.environment["CORTA_FEEDBACK_STAGE"] else {
            throw XCTSkip(
                "Set TEST_RUNNER_CORTA_FEEDBACK_STAGE using stage-feedback-ui.sh; "
                    + "the app cannot use another app's sandbox container."
            )
        }
        let stage = URL(fileURLWithPath: externalStage)
        let app = Self.launchFeedbackApp(stage: stage)
        addTeardownBlock { app.terminate() }
        defer { app.terminate() }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(
            app.buttons["Secure Keyboard Entry is enabled. Click to open Privacy & Security settings."].exists)
        let original = app.windows.firstMatch.frame
        app.typeKey("=", modifierFlags: .command)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        // A font change keeps the window frame; only the grid refits.
        XCTAssertEqual(app.windows.firstMatch.frame, original)
        XCTAssertFalse(app.windows.firstMatch.label.contains("×"))
        app.typeKey("0", modifierFlags: .command)
        try exerciseTabs(in: app)
        for mode in ["Dark", "Light", "Dark", "Light"] {
            try checkAppearance(mode, in: app, stage: stage)
        }
        try checkSettingsPages(in: app, stage: stage)
    }

    /// The development build from the test bundle's products, against the
    /// staged config and fixture shell, in English; launched.
    @MainActor
    private static func launchFeedbackApp(stage: URL) -> XCUIApplication {
        let shell = stage.appendingPathComponent("fixture.sh")
        let products = Bundle(for: Self.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = XCUIApplication(url: products.appendingPathComponent("CortaDev.app").resolvingSymlinksInPath())
        app.launchEnvironment["CORTA_STAGE_DIR"] = stage.path
        app.launchEnvironment["HOME"] = stage.path
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launchEnvironment["SHELL"] = shell.path
        app.launchArguments = UIFixtures.arguments(locale: "en_US")
        app.terminate()
        app.launch()
        return app
    }

    /// Rename a new tab inline, switch tabs, cancel a rename, commit one
    /// left open by clicking another tab, and add a tab from the menu.
    @MainActor
    private func exerciseTabs(in app: XCUIApplication) throws {
        app.typeKey("t", modifierFlags: .command)
        let strip = app.windows.firstMatch.tabGroups["tab-strip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 5))
        func tab(_ name: String) -> XCUIElement {
            strip.radioButtons.matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        let file = app.menuBars.firstMatch.menuBarItems["File"]
        file.click()
        file.menuItems["Rename Tab…"].click()
        let title = app.textFields.matching(identifier: "tab-title-editor").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        // The editor sits in the selected tab, where its name was.
        let editingTab = strip.radioButtons.allElementsBoundByIndex.first { ($0.value as? Int) == 1 }
        if let editingTab {
            XCTAssertTrue(editingTab.frame.insetBy(dx: -2, dy: -2).contains(title.frame))
        }
        keep(app.windows.firstMatch.screenshot(), named: "feedback-inline-rename")
        title.typeText("TableFixture")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.windows["TableFixture"].waitForExistence(timeout: 3))
        app.typeKey("[", modifierFlags: [.command, .shift])
        XCTAssertFalse(app.windows["TableFixture"].exists)
        app.typeKey("]", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.windows["TableFixture"].exists)
        let namedTab = tab("TableFixture")
        XCTAssertTrue(namedTab.exists)
        namedTab.doubleClick()
        XCTAssertTrue(app.textFields["tab-title-editor"].waitForExistence(timeout: 3))
        app.textFields["tab-title-editor"].typeText("CanceledName")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.windows["TableFixture"].exists)
        // A rename left open while another tab is clicked commits, rather
        // than stranding its editor and leaving the tab blank.
        app.typeKey("[", modifierFlags: [.command, .shift])
        file.click()
        file.menuItems["Rename Tab…"].click()
        XCTAssertTrue(app.textFields["tab-title-editor"].waitForExistence(timeout: 3))
        app.textFields["tab-title-editor"].typeText("Pending")
        namedTab.click()
        XCTAssertTrue(app.windows["TableFixture"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["tab-title-editor"].exists)
        XCTAssertTrue(tab("Pending").exists)
        namedTab.rightClick()
        let newTab = try XCTUnwrap(app.menuItems.matching(identifier: "New Tab")
            .allElementsBoundByIndex.first(where: { $0.isHittable })
            ?? app.menuItems["New Tab"])
        newTab.click()
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: strip.radioButtons)
        waitForExpectations(timeout: 5)
        app.typeKey("[", modifierFlags: [.command, .shift])
    }

    /// Switching to `mode` persists it, and the titlebar stays opaque and
    /// takes the mode's shade.
    @MainActor
    private func checkAppearance(_ mode: String, in app: XCUIApplication, stage: URL) throws {
        let view = app.menuBars.firstMatch.menuBarItems["View"]
        view.click()
        view.menuItems["Theme"].hover()
        view.menuItems[mode].click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let config = try String(contentsOf: stage.appendingPathComponent("config"), encoding: .utf8)
        XCTAssertTrue(
            config.contains("appearance = \(mode.lowercased())"), "Appearance must persist in the isolated config")
        let shot = app.windows.firstMatch.screenshot()
        keep(shot, named: "feedback-tabs-\(mode)")
        // The source window image retains alpha. A transparent titlebar
        // must not survive any light/dark transition.
        let image = try XCTUnwrap(shot.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let crop = try XCTUnwrap(image.cropping(to: CGRect(x: image.width*3/5, y: 20, width: 1, height: 1)))
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(pixel[3], 255, "Titlebar must remain opaque in \(mode)")
        if mode == "Light" {
            XCTAssertGreaterThan(pixel[0], 120, "Light titlebar must not expose a black desktop")
        } else {
            XCTAssertLessThan(pixel[0], 120, "Dark appearance must actually apply")
        }
    }

    /// The input-source badge from Keyboard & Mouse, then a theme from
    /// Appearance, each persisted.
    @MainActor
    private func checkSettingsPages(in app: XCUIApplication, stage: URL) throws {
        app.typeKey(",", modifierFlags: .command)
        let keyboardSettings = app.windows["Corta.Settings"]
        XCTAssertTrue(keyboardSettings.waitForExistence(timeout: 5))
        keyboardSettings.settingsCategory("Keyboard & Mouse").click()
        let indicatorMode = keyboardSettings.popUpButtons["input-source-indicator-mode"]
        indicatorMode.click()
        indicatorMode.menuItems["Always in focused pane"].click()
        keyboardSettings.buttons[XCUIIdentifierCloseWindow].click()
        let badge = app.staticTexts["input-source-indicator"]
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        keep(app.windows.firstMatch.screenshot(), named: "feedback-input-source")
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["Corta.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.settingsCategory("Appearance").click()
        settings.settingsCategory("Themes").click()
        XCTAssertTrue(settings.buttons["theme-choice-corta"].waitForExistence(timeout: 3))
        XCTAssertTrue(settings.buttons["theme-choice-mono"].exists)
        settings.buttons["theme-choice-solarized"].click()
        let config = try String(contentsOf: stage.appendingPathComponent("config"), encoding: .utf8)
        // The light-mode card: dark mode keeps its own theme.
        XCTAssertTrue(config.contains("theme = light:solarized,dark:corta"))
        settings.settingsCategory("Appearance").click()
        let preview = settings.descendants(matching: .any).matching(identifier: "appearance-preview").firstMatch
        XCTAssertEqual(preview.value as? String, "light")
        keep(settings.screenshot(), named: "feedback-settings")
        settings.buttons[XCUIIdentifierCloseWindow].click()
    }

    @MainActor
    private func keep(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

}
