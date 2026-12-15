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

import Carbon.HIToolbox
import XCTest

/// Remote context and SFTP against the live app, end to end, with nothing on
/// the machine changed: a throwaway stage directory carries the config, a
/// script named `ssh` stands in for a remote shell (it prints a banner, reports
/// a remote `OSC 7`, then runs `/bin/sh -i`), and `CORTA_SFTP_SSH` points the
/// SFTP channel at a script that `exec`s the real OpenSSH `sftp-server` on a
/// staged directory — so the wire protocol, the engine, the browser and the
/// remote-edit flow all run against genuine OpenSSH, the one thing the
/// in-memory fake server cannot vouch for. `CORTA_STAGE_DIR` (`AppPaths`) is
/// what keeps the launched app out of the developer's own config and
/// Application Support: `$HOME` does not move either on macOS.
///
/// Not covered here, and still a human's to judge: authentication and
/// host-key handling (there is no ssh in the loop), and anything about how
/// the panes *look* — they are Metal surfaces with no accessibility
/// content, so the assertions are on window titles, menus, the browser's
/// controls, and files on disk.
final class RemoteWorkflowUITests: XCTestCase {
    /// The sandboxed runner can read a stage made by the app’s shell.
    /// Each test reserves its own name and refuses to reuse an existing path.
    private var stage: URL {
        URL(fileURLWithPath: "/private/tmp/corta-remote-ui-\(UUID().uuidString)", isDirectory: true)
    }

    /// The input source the machine had before the test, restored in
    /// `tearDown` (`LatinInputSource`).
    private var previousInputSource: TISInputSource?

    override func setUpWithError() throws {
        continueAfterFailure = false
        previousInputSource = LatinInputSource.select()
    }

    override func tearDownWithError() throws {
        LatinInputSource.restore(previousInputSource)
    }

    /// Two launches. The first is an ordinary terminal that runs the
    /// staging script (`stage-remote-ui.sh`, a resource of this bundle)
    /// and is closed. The second is the staged one — `SHELL` is
    /// the script named `ssh`, so the first pane is spawned *as* a remote
    /// launcher, the path an ssh preset takes — and walks: badge → browser
    /// (asked first, host prefilled) → listing from the real sftp-server →
    /// Edit (the "editor" rewrites the managed copy) → the upload prompt →
    /// the remote file changed, no partial left → the fake remote shell
    /// exits → Reconnect → the badge is back → the stage is removed.
    /// The browser window, found by its identifier: its title is the host
    /// once one is decided, and "Remote Files" before.
    @MainActor
    private func connectedBrowserWindow(_ app: XCUIApplication) -> XCUIElement {
        app.windows["Corta.SFTPBrowser"]
    }

    @MainActor
    func testPresetBadgeBrowseEditUploadAndReconnect() throws {
        // Typed commands must not go through a Pinyin or Kana input method.
        let previous = LatinInputSource.select()
        addTeardownBlock { LatinInputSource.restore(previous) }
        let stage = self.stage
        let app = try launchOnStage(stage)
        let window = app.windows.firstMatch

        // The far end reports `file://fakebox<stage>/remote/srv/app`; the
        // badge follows within one process-facts interval.
        XCTAssertTrue(
            waitUntil(timeout: 10) { app.windows.firstMatch.title.contains("Remote: fakebox · app") },
            "title was: \(app.windows.firstMatch.title)")

        // Keystrokes reach the fake remote shell (a baseline for the same
        // check after the browser window has come and gone).
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()
        app.typeText("touch \(stage.path)/typed0\n")
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                FileManager.default.fileExists(atPath: stage.appendingPathComponent("typed0").path)
            },
            "keystrokes must reach the remote pane")

        let shellMenu = app.menuBarItems["Shell"]
        askHostThenConnect(app, stage: stage)

        let readme = checkListing(app, stage: stage)

        try editAndUpload(readme, in: app, stage: stage)

        exitAndReconnect(app, stage: stage)

        // The staged config was read: its preset is offered. (Asserted, not
        // driven — XCUITest clicks on a delegate-rebuilt submenu do not
        // reliably fire; the spawn path under test is the same one.)
        shellMenu.click()
        let presets = shellMenu.menuItems["New Pane with Preset"]
        XCTAssertTrue(
            presets.waitForExistence(timeout: 2),
            "Shell menu items: \(shellMenu.menuItems.allElementsBoundByIndex.map(\.title))")
        presets.click()
        XCTAssertTrue(presets.menuItems["fakebox"].waitForExistence(timeout: 2), "the config's preset must be listed")
        // Leave the menu through a harmless item — performing an item is
        // the one exit that reliably ends menu tracking; Escape left it
        // holding the next keystrokes.
        shellMenu.menuItems["Clear Screen"].click()

        // Clean up through the same terminal — the runner cannot write
        // outside its container. Click into the content first: a menu
        // that was just open otherwise keeps the keystrokes.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        removeStage(stage, in: app)
        XCTAssertTrue(
            waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: stage.path) },
            "the stage must be gone")
    }

    @MainActor private func removeStage(_ stage: URL, in app: XCUIApplication) {
        let nonce = String(stage.lastPathComponent.suffix(36))
        guard UUID(uuidString: nonce) != nil, stage.path == "/private/tmp/corta-remote-ui-\(nonce)" else {
            XCTFail("Unexpected remote fixture path")
            return
        }
        guard let script = Bundle(for: Self.self).url(forResource: "stage-remote-ui", withExtension: "sh")
        else { return XCTFail("Missing staging script") }
        let quoted = script.path.replacingOccurrences(of: "'", with: "'\\''")
        app.typeText("/bin/sh '\(quoted)' '\(stage.path)' \(nonce) cleanup\n")
    }

    /// Stages the fixture through a first, plain-shell launch (the runner
    /// cannot write where the app's children read), then relaunches with
    /// the staged `ssh` as the shell, so the first pane is a remote launcher.
    @MainActor
    private func launchOnStage(_ stage: URL) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CORTA_RESTORE_WINDOWS"] = "0"
        app.launchArguments = ["-CortaFixturePasteboard", UUID().uuidString]
        // `/bin/sh`, not the login shell: no rc files, so the prompt is up
        // at once and nothing swallows the typed line.
        app.launchEnvironment["SHELL"] = "/bin/sh"
        let bootstrap = try UIFixtures.stage("remote-bootstrap")
        app.launchEnvironment["CORTA_STAGE_DIR"] = bootstrap.path
        app.launchEnvironment["HOME"] = bootstrap.path
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.windows.firstMatch.click()
        // The staging script ships as a resource of this test bundle —
        // under DerivedData, which the app can read — so one short line is
        // all the terminal has to be typed.
        let script = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "stage-remote-ui", withExtension: "sh"))
        // A nonce, so a stage left by an earlier run that failed before its
        // own cleanup is never mistaken for this one.
        let nonce = String(stage.lastPathComponent.suffix(36))
        let quoted = script.path.replacingOccurrences(of: "'", with: "'\\''")
        app.typeText("/bin/sh '\(quoted)' '\(stage.path)' \(nonce)\n")
        XCTAssertTrue(
            waitUntil(timeout: 20) {
                FileManager.default.fileExists(atPath: stage.appendingPathComponent("ready-\(nonce)").path)
            },
            "the staging script must have run in the first terminal")
        app.terminate()

        app.launchEnvironment["CORTA_STAGE_DIR"] = stage.path
        app.launchEnvironment["HOME"] = stage.path
        app.launchEnvironment["CORTA_SFTP_SSH"] = stage.appendingPathComponent("bin/sftp-ssh").path
        app.launchEnvironment["SHELL"] = stage.appendingPathComponent("bin/ssh").path
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func askHostThenConnect(_ app: XCUIApplication, stage: URL) {
        // Shell ▸ Browse Remote Files… is offered for a remote pane, and
        // the first connection to a reported host is a question: the
        // browser opens on its host-entry step with the name prefilled.
        let shellMenu = app.menuBarItems["Shell"]
        shellMenu.click()
        let browse = shellMenu.menuItems["Browse Remote Files…"]
        XCTAssertTrue(browse.waitForExistence(timeout: 2))
        XCTAssertTrue(browse.isEnabled, "a remote pane must offer the browser")
        browse.click()
        let browser = app.windows["Corta.SFTPBrowser"]
        let spawnedAtOpen = FileManager.default.fileExists(atPath: stage.appendingPathComponent("sftp-ssh.log").path)
        XCTAssertTrue(
            browser.waitForExistence(timeout: 5),
            "the browser must open on the host question; windows: \(app.windows.allElementsBoundByIndex.map(\.title)), "
                + "dialogs: \(app.dialogs.allElementsBoundByIndex.map(\.title)), sheets: \(app.sheets.count)"
        )
        let hostField = browser.textFields.firstMatch
        XCTAssertTrue(hostField.waitForExistence(timeout: 2))
        XCTAssertEqual(hostField.value as? String, "fakebox", "the reported host is prefilled, not connected to")
        XCTAssertTrue(
            browser.staticTexts.element(matching: NSPredicate(format: "value CONTAINS 'reported that it is on'"))
                .exists, "the provenance of the name must be stated")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: stage.appendingPathComponent("sftp-ssh.log").path),
            "nothing may be spawned before Connect (spawned at open: \(spawnedAtOpen), state: "
                + "\(browser.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label })); log: "
                + "\((try? String(contentsOf: stage.appendingPathComponent("sftp-ssh.log"), encoding: .utf8)) ?? "-"); "
                + "windows: \(app.windows.allElementsBoundByIndex.map(\.title))"
        )
        browser.buttons["Connect"].click()
    }

    @MainActor
    private func checkListing(_ app: XCUIApplication, stage: URL) -> XCUIElement {
        // A real OpenSSH sftp-server answers the listing.
        let readme = app.staticTexts["README.md"]
        XCTAssertTrue(
            readme.waitForExistence(timeout: 10),
            "listing from sftp-server; windows: \(app.windows.allElementsBoundByIndex.map(\.title)); texts: "
                + "\(app.staticTexts.allElementsBoundByIndex.prefix(30).map { $0.value as? String ?? $0.label }); "
                + "cells: \(app.cells.count) rows: \(app.tableRows.count) outlines: \(app.outlines.count) log: "
                + "\((try? String(contentsOf: stage.appendingPathComponent("sftp-ssh.log"), encoding: .utf8)) ?? "-")"
        )
        XCTAssertTrue(app.staticTexts["big.bin"].exists)
        XCTAssertTrue(app.staticTexts["src"].exists)
        XCTAssertTrue(
            waitUntil(timeout: 5) {
                app.windows["Corta.SFTPBrowser"].title.contains("fakebox")
            }, "the browser is titled with its host once connected")
        XCTAssertTrue(
            (try? String(contentsOf: stage.appendingPathComponent("sftp-ssh.log"), encoding: .utf8))?
                .contains("-s -- fakebox sftp") == true, "the channel's argv")
        return readme
    }

    @MainActor
    private func editAndUpload(_ readme: XCUIElement, in app: XCUIApplication, stage: URL) throws {
        // Edit: the file is downloaded to a managed copy under the *staged*
        // Application Support and the open-file-command runs on it; the
        // "editor" rewrites the copy, as a real one saving would.
        readme.click()
        // Edit lives in the toolbar's More Actions menu. At the window's
        // opening width the toolbar overflows and that menu sits behind the
        // overflow chevron, as a submenu; at a wider one it is a button.
        let toolbar = connectedBrowserWindow(app).toolbars.firstMatch
        let more = toolbar.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'More actions' OR title == 'More actions'")).firstMatch
        // The connected toolbar is rebuilt once the listing arrives; give
        // it a moment before deciding the menu is in the overflow.
        if more.waitForExistence(timeout: 3) {
            more.click()
        } else {
            let overflow = toolbar.popUpButtons["more toolbar items"]
            XCTAssertTrue(
                overflow.waitForExistence(timeout: 2),
                "the toolbar's overflow menu; toolbar: \(toolbar.debugDescription); windows: "
                    + "\(app.windows.allElementsBoundByIndex.map { $0.identifier + "|" + $0.title })"
            )
            overflow.click()
            let submenu = app.menuItems["More actions"]
            XCTAssertTrue(submenu.waitForExistence(timeout: 2), "More Actions in the overflow")
            submenu.hover()
        }
        let edit = app.menuItems["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 2))
        edit.click()
        let editorLog = stage.appendingPathComponent("editor.log")
        XCTAssertTrue(
            waitUntil(timeout: 10) { FileManager.default.fileExists(atPath: editorLog.path) },
            "the editor command must run")
        let logged = try String(contentsOf: editorLog, encoding: .utf8)
        let copyPath = try XCTUnwrap(
            logged.split(separator: " ").dropFirst().first.map(String.init), "editor.log: \(logged)")
        XCTAssertTrue(copyPath.hasSuffix("/README.md"), "opened: \(copyPath)")
        XCTAssertTrue(
            copyPath.hasPrefix(stage.appendingPathComponent("ApplicationSupport/RemoteEdit/fakebox").path),
            "a managed copy under the *staged* store, never the real one: \(copyPath)")

        // The watch notices the save; uploading is an explicit question
        // naming the file and the host.
        let prompt = app.dialogs.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 10), "the upload prompt must appear after a local edit")
        XCTAssertTrue(prompt.staticTexts["Upload Changes?"].exists)
        XCTAssertTrue(
            prompt.staticTexts.element(matching: NSPredicate(format: "value CONTAINS 'fakebox'")).exists,
            "the prompt must name the host")
        prompt.buttons["Upload"].click()
        let remoteReadme = stage.appendingPathComponent("remote/srv/app/README.md")
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                (try? String(contentsOf: remoteReadme, encoding: .utf8)) == "hello, edited\n"
            }, "the remote file must carry the upload")
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: stage.appendingPathComponent("remote/srv/app").path)
        XCTAssertFalse(leftovers.contains { $0.contains(".corta-part") }, "no partial left: \(leftovers)")
    }

    @MainActor
    private func exitAndReconnect(_ app: XCUIApplication, stage: URL) {
        // Back to the terminal: the fake remote shell exits, the pane goes
        // local (no badge), Reconnect is offered and starts a new
        // connection whose far end reports again.
        // AppKit combines the title and host subtitle in accessibility.
        let connectedBrowser = app.windows["Corta.SFTPBrowser"]
        connectedBrowser.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(waitUntil(timeout: 5) { app.windows.count == 1 }, "the browser must close")
        let terminal = app.windows.firstMatch
        terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        // Typing must reach the fake remote shell: prove it with a file
        // before asking it to exit.
        app.typeText("touch \(stage.path)/typed\n")
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                FileManager.default.fileExists(atPath: stage.appendingPathComponent("typed").path)
            },
            "keystrokes must reach the pane after the browser window closed (first responder)")
        app.typeText("exit\n")
        XCTAssertTrue(
            waitUntil(timeout: 10) { !app.windows.firstMatch.title.contains("Remote:") },
            "a dead launcher's report must not keep the badge: \(app.windows.firstMatch.title)")
        let shellMenu = app.menuBarItems["Shell"]
        shellMenu.click()
        let reconnect = shellMenu.menuItems["Reconnect to Host"]
        XCTAssertTrue(reconnect.waitForExistence(timeout: 2))
        XCTAssertTrue(reconnect.isEnabled, "a dead remote launcher must offer Reconnect")
        reconnect.click()
        XCTAssertTrue(
            waitUntil(timeout: 10) { app.windows.firstMatch.title.contains("Remote: fakebox · app") },
            "the new connection's report must bring the badge back: \(app.windows.firstMatch.title)")
        // The rebuilt pane must take keystrokes without a click — a
        // reconnect that leaves the keyboard dead is the first-responder
        // bug `CLAUDE.md` warns about.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.typeText("touch \(stage.path)/typed2\n")
        XCTAssertTrue(
            waitUntil(timeout: 10) {
                FileManager.default.fileExists(atPath: stage.appendingPathComponent("typed2").path)
            },
            "keystrokes must reach the reconnected pane")
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}

extension RemoteWorkflowUITests {
    /// A real table-row drag held over Finder. Finder reads the pasteboard on a
    /// timer during the hover: with a provider that answers by downloading,
    /// its main thread waited on Corta and nothing here could reach it.
    @MainActor
    func testFileRowHeldOverFinderDownloadsOnlyWhenDropped() throws {
        let stage = self.stage
        let app = try launchOnStage(stage)
        defer { app.terminate() }
        let terminal = app.windows.firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { terminal.title.contains("Remote: fakebox") })
        terminal.click()
        askHostThenConnect(app, stage: stage)
        let readme = checkListing(app, stage: stage)
        let browser = connectedBrowserWindow(app)
        let title = browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 12))
        title.click(forDuration: 0.1, thenDragTo: title.withOffset(CGVector(dx: 20 - browser.frame.minX, dy: 0)))

        let downloads = stage.appendingPathComponent("downloads-" + stage.lastPathComponent.suffix(36))
        XCTAssertTrue(NSWorkspace.shared.open(downloads))
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        let destination = finder.windows[downloads.lastPathComponent]
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        defer { if destination.exists { destination.buttons[XCUIIdentifierCloseWindow].click() } }
        let finderTitle = destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: 12))
        let screenWidth = try XCTUnwrap(NSScreen.main).frame.width
        finderTitle.click(
            forDuration: 0.1,
            thenDragTo: finderTitle.withOffset(CGVector(dx: screenWidth - 650 - destination.frame.minX, dy: 0)))
        app.activate()

        let dropPoint = destination.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7))
        readme.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .click(forDuration: 0.2, thenDragTo: dropPoint, withVelocity: .default, thenHoldForDuration: 3)
        let downloaded = downloads.appendingPathComponent("README.md")
        XCTAssertTrue(waitUntil(timeout: 15) {
            (try? String(contentsOf: downloaded, encoding: .utf8)) == "hello\n"
        }, "Finder receives the remote file after a hover")
        XCTAssertTrue(browser.exists)
        browser.buttons[XCUIIdentifierCloseWindow].click()
        terminal.click()
        removeStage(stage, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !FileManager.default.fileExists(atPath: stage.path) },
            "left in the stage: \((try? FileManager.default.subpathsOfDirectory(atPath: stage.path)) ?? [])")
    }
}
