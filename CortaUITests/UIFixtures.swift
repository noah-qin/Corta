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

/// The stages `stage-ui-fixtures.sh` prepares, and the app launched against
/// one. The UI-test runner is sandboxed: what it writes lands in its own
/// container, which the app cannot read, so a stage a test wrote for itself
/// was silently not the one the app loaded — it started with the user's
/// prompt and an 80×24 grid, and the test failed on what it then saw.
enum UIFixtures {
    /// The prepared stage named `name`, or a setup failure that says how to prepare
    /// it — never a test run against whatever the app finds instead.
    static func stage(_ name: String) throws -> URL {
        guard let root = ProcessInfo.processInfo.environment["CORTA_UI_FIXTURES"] else {
            throw NSError(
                domain: "CortaUITests.Setup", code: 1, userInfo: [
                    NSLocalizedDescriptionKey:
                        "setup failure: set TEST_RUNNER_CORTA_UI_FIXTURES using CortaUITests/stage-ui-fixtures.sh;"
                        + " the runner's sandbox cannot write a stage the app can read.",
                ])
        }
        let stage = URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(name)
        // The app runs shell commands in these directories. Only accept
        // the fixture script's temporary paths, including after resolution.
        let config = stage.appendingPathComponent("config")
        guard root.wholeMatch(of: /\/private\/tmp\/corta-ui-fixtures\.[A-Za-z0-9]{6}/) != nil,
            name.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil,
            isCanonicalPath(config.path)
        else {
            throw NSError(
                domain: "CortaUITests.Setup", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "setup failure: stage-ui-fixtures.sh made no stage named \(name)",
                ])
        }
        return stage
    }

    // Foundation may shorten /private/tmp to /tmp when resolving URLs.
    // Compare the physical path so a symlink anywhere in the fixture still fails.
    private static func isCanonicalPath(_ path: String) -> Bool {
        guard let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        return String(cString: resolved) == path
    }

    /// The development app built beside this runner — not Launch Services'
    /// pick among the checkouts that share its bundle identifier — against
    /// `stage`, with the stage's zshrc and English.
    @MainActor static func app(
        stage: URL, runner: AnyClass, usingTestTarget: Bool = false
    ) -> XCUIApplication {
        let products = Bundle(for: runner).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let product = ProcessInfo.processInfo.environment["CORTA_UI_APP_NAME"] ?? "CortaDev"
        let applicationURL = products.appendingPathComponent(product + ".app").resolvingSymlinksInPath()
        print("UI fixture application: \(applicationURL.path)")
        // XCTest owns the target path in its run configuration. The default
        // target avoids explicit-URL launch failures on measurement runners.
        let app = usingTestTarget ? XCUIApplication() : XCUIApplication(url: applicationURL)
        app.launchArguments = UIFixtures.arguments()
        app.launchEnvironment["HOME"] = stage.path
        app.launchEnvironment["CORTA_STAGE_DIR"] = stage.path
        app.launchEnvironment["ZDOTDIR"] = stage.path
        app.launchEnvironment["SHELL"] = "/bin/zsh"
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        return app
    }

    /// A language override must not discard the launch's private clipboard.
    static func arguments(language: String = "en", locale: String? = nil) -> [String] {
        var values = ["-AppleLanguages", "(\(language))", "-CortaFixturePasteboard", UUID().uuidString]
        if let locale { values += ["-AppleLocale", locale] }
        return values
    }

    /// Both processes use a fresh, named pasteboard. Never save or replace
    /// the user's clipboard, including when a test fails during launch.
    @MainActor static func clipboard(for app: XCUIApplication) throws -> NSPasteboard {
        let arguments = app.launchArguments
        let index = try XCTUnwrap(arguments.firstIndex(of: "-CortaFixturePasteboard"))
        let name = try XCTUnwrap(arguments.dropFirst(index + 1).first)
        let id = try XCTUnwrap(UUID(uuidString: name))
        return NSPasteboard(name: .init("dev.noahqin.Corta.tests." + id.uuidString))
    }

    /// Fails as a *setup* failure unless the pane shows the stage's prompt:
    /// a feature assertion after a missed fixture reports a feature bug
    /// that is not there.
    @MainActor static func requireFixturePrompt(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let terminal = app.textViews.firstMatch
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if (terminal.value as? String)?.contains("demo ❯") == true { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail(
            "setup failure: the app did not load the fixture's zshrc (no `demo ❯` prompt)"
                + " — check CORTA_UI_FIXTURES, not the feature",
            file: file, line: line)
    }
}

extension XCUIElement {
    /// A category row in the Settings window's sidebar, once the sidebar is
    /// there: the window can exist a moment before its outline does.
    /// A context menu's item by title. The Edit menu holds one of the same
    /// name, so `menuItems[title]` matched two; only the open menu's is
    /// hittable.
    func openContextMenuItem(_ title: String) -> XCUIElement {
        let matches = menuItems.matching(NSPredicate(format: "title == %@", title))
        return matches.allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch
    }

    func settingsCategory(_ name: String) -> XCUIElement {
        let sidebar = outlines.firstMatch
        _ = sidebar.waitForExistence(timeout: 5)
        return sidebar.buttons[name]
    }
}
